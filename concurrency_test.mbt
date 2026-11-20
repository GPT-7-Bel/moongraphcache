///|
priv enum EditState {
  Pending
  Accepted
  Rejected
}

///|
fn edit_result(index : Int32, value : String) -> Json {
  let ticket : Map[String, Json] = {
    "__typename": Json("Ticket"),
    "id": Json("37"),
  }
  if index != 2 {
    ticket["status"] = Json(value)
  }
  if index != 0 {
    ticket["owner"] = Json(value)
  }
  { "edit": Json::object(ticket) }
}

///|
/// Look at only the authors of one field, in descending request start order.
fn expected_field(
  states : Array[EditState],
  authors : Array[Int32],
  confirmed_only : Bool,
) -> String {
  for author in authors {
    match states[author] {
      Accepted => return "server-" + author.to_string()
      Pending if !confirmed_only => return "local-" + author.to_string()
      _ => ()
    }
  }
  "original"
}

///|
fn check_projections(
  cache : @moongraphcache.Cache,
  detail : @moongraphcache.Operation,
  states : Array[EditState],
) -> Unit raise {
  for confirmed_only in [true, false] {
    let expected : Json = {
      "ticket": {
        "status": Json(expected_field(states, [1, 0], confirmed_only)),
        "owner": Json(expected_field(states, [2, 1], confirmed_only)),
      },
    }
    let view = if confirmed_only {
      cache.read_confirmed(detail)
    } else {
      cache.read(detail)
    }
    assert_true(view.complete())
    assert_eq(view.data, expected)
  }
}

///|
test "overlapping ticket fields agree with request order for every settlement order and outcome" {
  let seed = @moongraphcache.prepare(
    "{ ticket { __typename id status owner } }",
  )
  let detail = @moongraphcache.prepare("{ ticket { status owner } }")
  let edits = ["status", "status owner", "owner"].map(fields => {
    @moongraphcache.prepare(
      "mutation { edit { __typename id " + fields + " } }",
    )
  })
  for
    order in [[0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]] {
    for accepted_mask in 0..<8 {
      let cache = @moongraphcache.Cache::new()
      cache.write(seed, {
        "ticket": {
          "__typename": "Ticket",
          "id": "37",
          "status": "original",
          "owner": "original",
        },
      })
      let requests = edits.map(op => cache.begin(op))
      let states : Array[EditState] = [Pending, Pending, Pending]
      for i, req in requests {
        req.optimistic(edit_result(i, "local-" + i.to_string()))
      }
      check_projections(cache, detail, states)
      for i in order {
        if (accepted_mask & (1 << i)) != 0 {
          requests[i].resolve(edit_result(i, "server-" + i.to_string()))
          states[i] = Accepted
        } else {
          requests[i].reject()
          states[i] = Rejected
        }
        check_projections(cache, detail, states)
      }
    }
  }
}
