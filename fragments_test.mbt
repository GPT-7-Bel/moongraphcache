///|
test "aliased discriminators select concrete branches in mixed lists" {
  let cache = @moongraphcache.Cache::new()
  let schema = @moongraphcache.FragmentSchema::new(possible_types={
    "Hit": ["Card", "Person"],
    "Assigned": ["Card", "Job"],
  })
  let doc =
    #|query Hits($details: Boolean!) {
    #|  hits { kind: __typename ...Shared ... on Card { label: title }
    #|    ... on Person @include(if: $details) { label: name }
    #|  }
    #|}
    #|fragment Shared on Hit { id ... on Assigned { assigned } }
  let all = @moongraphcache.prepare(
    doc,
    variables={ "details": Json(true) },
    schema~,
  )
  let less = @moongraphcache.prepare(
    doc,
    variables={ "details": Json(false) },
    schema~,
  )
  let data : Json = {
    "hits": [
      { "kind": "Card", "id": "1", "label": "Review", "assigned": true },
      { "kind": "Person", "id": "1", "label": "Sam" },
      null,
    ],
  }
  cache.write(all, data)
  assert_true(cache.read(all).complete())
  assert_eq(cache.read(all).data, data)
  assert_eq(cache.read(less).data, {
    "hits": [
      { "kind": "Card", "id": "1", "label": "Review", "assigned": true },
      { "kind": "Person", "id": "1" },
      null,
    ],
  })
}

///|
test "same fragment reached through overlapping branches merges child selections" {
  let cache = @moongraphcache.Cache::new()
  let schema = @moongraphcache.FragmentSchema::new(query_type="Directory", possible_types={
    "Node": ["Card", "Job"],
  })
  let doc =
    #|{ ... on Directory { item { __typename meta { source } ...A ...B } } }
    #|fragment A on Node { ...Shared }
    #|fragment B on Card { ...Shared meta { rating } }
    #|fragment Shared on Node { meta { note } }
  let op = @moongraphcache.prepare(doc, schema~)
  let data : Json = {
    "item": {
      "__typename": "Card",
      "meta": { "note": "N", "rating": 1, "source": "S" },
    },
  }
  cache.write(op, data)
  assert_true(cache.read(op).complete())
  assert_eq(cache.read(op).data, data)
  assert_eq(
    @moongraphcache.Cache::restore(cache.snapshot()).read(op).data,
    data,
  )
}

///|
test "conditional type writes require a discriminator and retry atomically" {
  let cache = @moongraphcache.Cache::new()
  let source = @moongraphcache.prepare("{ item { id } }")
  cache.write(source, { "item": { "id": "7" } })
  let typed = @moongraphcache.prepare(
    "{ item { kind: __typename id ... on Ticket { memo } } }",
  )
  assert_eq(cache.read(typed).missing, ["/item/kind"])
  let events = []
  let stop = cache.watch(typed, v => events.push(v.data))
  let req = cache.begin(typed)
  let before = cache.snapshot()
  assert_true(
    cache_error(() => req.resolve({ "item": { "id": "7", "memo": "wrong" } }))
    is InvalidData(_),
  )
  assert_eq(cache.snapshot(), before)
  req.resolve({ "item": { "kind": "Ticket", "id": "7", "memo": "real" } })
  assert_true(cache.read(typed).complete())
  assert_eq(events.length(), 2)
  stop()
}

///|
test "reject duplicate, undefined, cyclic and conflicting fragment selections" {
  for
    invalid in [
      "{ ...A } fragment A on Query { x } fragment A on Query { y }", "{ ...A } fragment A on Query { ...Missing }",
      "{ ...A } fragment A on Query { nested { ...B } } fragment B on Item { ...A @skip(if: true) }",
      "{ item { ... on Card { label: title } ... on Card { label: detail } } }",
    ] {
    assert_true(
      cache_error(() => @moongraphcache.prepare(invalid)) is InvalidOperation(_),
    )
  }
}

///|
test "introspection rejects incomplete membership and a mutation on a read-only schema" {
  let root : Json = { "kind": "OBJECT", "name": "Root" }
  let result = fn(entries : Array[Json]) -> Json {
    {
      "__schema": {
        "queryType": { "name": "Root" },
        "mutationType": null,
        "types": Json::array(entries),
      },
    }
  }
  let schema = @moongraphcache.FragmentSchema::from_introspection(
    result([root]),
  )
  assert_true(
    cache_error(() => @moongraphcache.prepare("mutation { edit }", schema~))
    is InvalidOperation(_),
  )
  for
    entries in [
      [root, root],
      [root, { "kind": "INTERFACE", "name": "Node" }],
      [
        root,
        {
          "kind": "UNION",
          "name": "Hit",
          "possibleTypes": [{ "name": "Missing" }],
        },
      ],
    ] {
    assert_true(
      cache_error(() => {
        @moongraphcache.FragmentSchema::from_introspection(result(entries))
      })
      is InvalidOperation(_),
    )
  }
}

///|
test "entity cards use the configured key and follow optimistic edits and rollback" {
  let cache = @moongraphcache.Cache::new(key_fields={ "Card": "code" })
  let schema = @moongraphcache.FragmentSchema::new(possible_types={
    "Node": ["Card"],
  })
  let view = @moongraphcache.prepare_fragment(
    "fragment View on Node { ...Name note @include(if: $detail) } fragment Name on Card { label: title }",
    "View",
    variables={ "detail": Json(true) },
    schema~,
  )
  assert_true(cache.read_fragment(view, type_name="Card", id="a:1") is None)
  let op = @moongraphcache.prepare("{ list { __typename code title } }")
  cache.write(op, {
    "list": [{ "__typename": "Card", "code": "a:1", "title": "Ready" }],
  })
  let read = fn() {
    cache.read_fragment(view, type_name="Card", id="a:1").unwrap()
  }
  assert_eq(read().missing, ["/note"])
  assert_eq(read().data, { "label": "Ready" })
  assert_true(cache.read_fragment(view, type_name="Task", id="a:1") is None)
  let req = cache.begin(
    @moongraphcache.prepare(
      "mutation { update { __typename code title note } }",
    ),
  )
  req.optimistic({
    "update": {
      "__typename": "Card",
      "code": "a:1",
      "title": "Draft",
      "note": null,
    },
  })
  assert_true(read().complete())
  assert_eq(read().data, { "label": "Draft", "note": null })
  req.reject()
  assert_eq(read().missing, ["/note"])
  assert_eq(read().data, { "label": "Ready" })
  for
    bad in [
      "query Q { x } fragment View on Card { x }", "fragment View on Card { x ...View }",
    ] {
    assert_true(
      cache_error(() => @moongraphcache.prepare_fragment(bad, "View"))
      is InvalidOperation(_),
    )
  }
}
