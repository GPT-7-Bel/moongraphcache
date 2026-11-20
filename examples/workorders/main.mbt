///|
fn change_status(status : String) -> Json {
  {
    "changeStatus": {
      "__typename": "Ticket",
      "id": "37",
      "status": Json(status),
    },
  }
}

///|
fn main raise {
  let cache = @cache.Cache::new()
  let detail = @cache.prepare(
    "{ ticket(id: 37) { __typename id status note } }",
  )
  let edit = @cache.prepare(
    "mutation { changeStatus(id: 37) { __typename id status } }",
  )
  // Send a refresh, then let a new edit finish before that refresh returns.
  let refresh = cache.begin(detail)
  cache.write(edit, change_status("assigned"))
  refresh.resolve({
    "ticket": {
      "__typename": "Ticket",
      "id": "37",
      "status": "open",
      "note": "Inspect valve B",
    },
  })
  let after_refresh = cache.read(detail)
  assert_true(after_refresh.complete())
  json_inspect(after_refresh.data, content={
    "ticket": {
      "__typename": "Ticket",
      "id": "37",
      "status": "assigned",
      "note": "Inspect valve B",
    },
  })
  println("Late detail filled the note: " + after_refresh.data.stringify())

  let closing = cache.begin(edit)
  closing.optimistic(change_status("closed"))
  json_inspect(cache.read(detail).data, content={
    "ticket": {
      "__typename": "Ticket",
      "id": "37",
      "status": "closed",
      "note": "Inspect valve B",
    },
  })
  assert_true(cache.read_confirmed(detail) == after_refresh)
  println("Pending close: " + cache.read(detail).data.stringify())
  closing.reject()
  assert_true(cache.read(detail) == after_refresh)
  println("Rejected close: " + cache.read(detail).data.stringify())
}
