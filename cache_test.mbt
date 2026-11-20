///|
fn task_list() -> @moongraphcache.Operation raise {
  @moongraphcache.prepare("{ tasks { __typename id title } }")
}

///|
fn set_title() -> @moongraphcache.Operation raise {
  @moongraphcache.prepare("mutation { update { __typename id title } }")
}

///|
fn renamed(title : String) -> Json {
  { "update": { "__typename": "Task", "id": "7", "title": Json(title) } }
}

///|
fn[T] cache_error(
  action : () -> T raise @moongraphcache.CacheError,
) -> @moongraphcache.CacheError raise {
  try action() catch {
    err => err
  } noraise {
    _ => fail("expected cache operation to raise")
  }
}

///|
fn seed(
  cache : @moongraphcache.Cache,
  list : @moongraphcache.Operation,
) -> Unit raise {
  cache.write(list, {
    "tasks": [{ "__typename": "Task", "id": "7", "title": "Draft" }],
  })
}

///|
test "two views merge the same entity and distinguish missing fields from null" {
  let cache = @moongraphcache.Cache::new()
  let list = task_list()
  let one = @moongraphcache.prepare(
    "{ task(id: 7) { __typename id title note } }",
  )
  seed(cache, list)
  cache.write(one, { "task": { "__typename": "Task", "id": "7" } })
  assert_eq(cache.read(one).missing, ["/task/note"])
  cache.write(one, {
    "task": { "__typename": "Task", "id": "7", "title": "Ready", "note": null },
  })
  assert_true(cache.read(one).complete())
  json_inspect(cache.read(list).data, content={
    "tasks": [{ "__typename": "Task", "id": "7", "title": "Ready" }],
  })
}

///|
test "argument order, aliases and variable defaults share keys while list order matters" {
  let cache = @moongraphcache.Cache::new()
  let write = @moongraphcache.prepare(
    "query A($opts: Input = {b: [2, 3], a: 1}) { x: find(filter: $opts, limit: 1) { kind: __typename key: id label: title } }",
  )
  cache.write(write, { "x": { "kind": "Task", "key": "7", "label": "one" } })
  let read = @moongraphcache.prepare(
    "{ find(limit: 1, filter: {a: 1, b: [2,3]}) { title } }",
  )
  json_inspect(cache.read(read).data, content={ "find": { "title": "one" } })
  cache.write(set_title(), renamed("two"))
  json_inspect(cache.read(read).data, content={ "find": { "title": "two" } })
  let different = @moongraphcache.prepare(
    "{ find(limit: 1, filter: {a: 1, b: [3,2]}) { title } }",
  )
  assert_eq(cache.read(different).missing, ["/find"])
}

///|
test "watch delivers only changed projections and can unsubscribe" {
  let cache = @moongraphcache.Cache::new()
  let list = task_list()
  let events : Array[Json] = []
  let off = cache.watch(list, fn(view) { events.push(view.data) })
  assert_eq(events.length(), 1)
  seed(cache, list)
  cache.write(@moongraphcache.prepare("{ viewer }"), { "viewer": "unrelated" })
  cache.write(set_title(), renamed("Draft"))
  assert_eq(events.length(), 2)
  cache.write(set_title(), renamed("published"))
  assert_eq(events.length(), 3)
  off()
  cache.write(set_title(), renamed("again"))
  assert_eq(events.length(), 3)
}

///|
test "rejecting one edit preserves a newer optimistic edit and its eventual confirmed value" {
  let cache = @moongraphcache.Cache::new()
  let list = task_list()
  seed(cache, list)
  let old = cache.begin(set_title())
  let recent = cache.begin(set_title())
  old.optimistic(renamed("A"))
  recent.optimistic(renamed("B"))
  old.reject()
  json_inspect(cache.read(list).data, content={
    "tasks": [{ "__typename": "Task", "id": "7", "title": "B" }],
  })
  recent.resolve(renamed("B confirmed"))
  assert_true(cache_error(() => old.resolve(renamed("stale"))) is ClosedRequest)
  json_inspect(cache.read(list).data, content={
    "tasks": [{ "__typename": "Task", "id": "7", "title": "B confirmed" }],
  })
}

///|
test "late snapshots fill unseen fields while preserving fields confirmed by newer requests" {
  let cache = @moongraphcache.Cache::new()
  let op = @moongraphcache.prepare("{ task { __typename id title note } }")
  let initial = cache.begin(op)
  let old = cache.begin(set_title())
  old.optimistic(renamed("tentative"))
  cache.write(set_title(), renamed("current"))
  initial.resolve({
    "task": {
      "__typename": "Task",
      "id": "7",
      "title": "stale",
      "note": "new information",
    },
  })
  old.resolve(renamed("older confirmation"))
  json_inspect(cache.read(op).data, content={
    "task": {
      "__typename": "Task",
      "id": "7",
      "title": "current",
      "note": "new information",
    },
  })
}

///|
test "invalid response with a valid first row neither partially commits nor closes the request" {
  let cache = @moongraphcache.Cache::new()
  let list = task_list()
  seed(cache, list)
  let pending = cache.begin(list)
  let previous = cache.snapshot()
  assert_true(
    cache_error(() => {
      pending.resolve({
        "tasks": [{ "__typename": "Task", "id": "7", "title": "bad write" }, 42],
      })
    })
    is InvalidData("/tasks/1 expects an object, list or null"),
  )
  assert_eq(cache.snapshot(), previous)
  pending.reject()
  assert_true(cache_error(() => pending.reject()) is ClosedRequest)
}

///|
test "custom keys, embedded metadata and selected JSON scalars survive confirmed snapshots" {
  let cache = @moongraphcache.Cache::new(key_fields={ "Card": "code" })
  let op = @moongraphcache.prepare(
    "{ card { __typename code meta { color } raw } }",
  )
  let edit = @moongraphcache.prepare(
    "mutation { change { __typename code raw } }",
  )
  let data : Json = {
    "card": {
      "__typename": "Card",
      "code": "x:y",
      "meta": { "color": "red" },
      "raw": { "__ref": ["sample"] },
    },
  }
  cache.write(op, data)
  let update = cache.begin(edit)
  update.optimistic({
    "change": { "__typename": "Card", "code": "x:y", "raw": null },
  })
  let restored = @moongraphcache.Cache::restore(cache.snapshot())
  assert_eq(restored.read(op).data, data)
  restored.write(edit, {
    "change": { "__typename": "Card", "code": "x:y", "raw": 2 },
  })
  json_inspect(restored.read(op).data, content={
    "card": {
      "__typename": "Card",
      "code": "x:y",
      "meta": { "color": "red" },
      "raw": 2,
    },
  })
  update.reject()
  assert_eq(cache.read(op).data, data)
}

///|
test "operation selection, skipped fields, argument omission and explicit null" {
  let cache = @moongraphcache.Cache::new()
  let doc = "query One($v: Int, $show: Boolean! = false) { first: f(v: $v) hidden @include(if: $show) } query Two { another }"
  assert_true(
    cache_error(() => @moongraphcache.prepare(doc)) is InvalidOperation(_),
  )
  let one = @moongraphcache.prepare(doc, operation_name="One")
  cache.write(one, { "first": "no argument" })
  assert_true(cache.read(one).complete())
  json_inspect(cache.read(@moongraphcache.prepare("{ f }")).data, content={
    "f": "no argument",
  })
  let explicit = @moongraphcache.prepare(doc, operation_name="One", variables={
    "v": Json::null(),
    "show": Json(true),
  })
  assert_eq(cache.read(explicit).missing, ["/first", "/hidden"])
  assert_true(
    cache_error(() => @moongraphcache.prepare("{ x @unknownRule }"))
    is InvalidOperation(_),
  )
  assert_true(
    cache_error(() => {
      @moongraphcache.prepare("{ x ...F } fragment F on Query { y }")
    })
    is InvalidOperation(_),
  )
}

///|
test "reentrant observer writes, source mutation and result mutation are isolated" {
  let cache = @moongraphcache.Cache::new()
  let q = @moongraphcache.prepare("{ raw }")
  let seen : Array[Json] = []
  let off = cache.watch(q, fn(view) {
    if view.data is Object(obj) && obj.get("raw") is Some(Array(items)) {
      seen.push(items[0])
      if items[0] == Json(1) {
        cache.write(q, { "raw": [2] }) catch {
          _ => abort("valid nested write failed")
        }
      }
      items[0] = Json("callback mutation")
    }
  })
  let input : Array[Json] = [Json(1)]
  cache.write(q, { "raw": Json::array(input) })
  input[0] = Json("source mutation")
  assert_eq(seen, [Json(1), Json(2)])
  json_inspect(cache.read(q).data, content={ "raw": [2] })
  off()
}

///|
test "restore rejects unknown versions, duplicate fields and dangling references" {
  let unknown =
    #|{"format":"other","keyFields":{},"cells":[]}
  let duplicate =
    #|{"format":"moongraphcache/1","keyFields":{},"cells":[["ROOT_QUERY","v",["value",1]],["ROOT_QUERY","v",["value",2]]]}
  let dangling =
    #|{"format":"moongraphcache/1","keyFields":{},"cells":[["ROOT_QUERY","v",["ref","absent"]]]}
  for bad in [unknown, duplicate, dangling] {
    assert_true(
      cache_error(() => @moongraphcache.Cache::restore(bad))
      is InvalidSnapshot(_),
    )
  }
}

///|
test "confirmed projections ignore speculative values and preserve missing paths" {
  let cache = @moongraphcache.Cache::new()
  let list = task_list()
  let pending = cache.begin(list)
  pending.optimistic({
    "tasks": [{ "__typename": "Task", "id": "7", "title": "local" }],
  })
  assert_true(cache.read(list).complete())
  assert_eq(cache.read_confirmed(list).missing, ["/tasks"])
  seed(cache, list)
  let edit = cache.begin(set_title())
  edit.optimistic(renamed("editing"))
  let confirmed = cache.read_confirmed(list)
  assert_true(
    confirmed == @moongraphcache.Cache::restore(cache.snapshot()).read(list),
  )
  assert_true(confirmed != cache.read(list))
  edit.resolve(renamed("accepted"))
  pending.reject()
  assert_true(cache.read_confirmed(list) == cache.read(list))
}
