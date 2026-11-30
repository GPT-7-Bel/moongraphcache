///|
/// Documents used by both the client and its HTTP transport.
fn card_fragment() -> String {
  "fragment TaskCard on Task { id title }"
}

///|
pub fn list_document() -> String {
  "query Tasks { tasks { __typename ...TaskCard } } " + card_fragment()
}

///|
pub fn detail_document() -> String {
  "query Detail { task(id: \"7\") { __typename ...TaskCard note } } " +
  card_fragment()
}

///|
pub fn rename_document() -> String {
  "mutation Rename($title: String!) { rename(id: \"7\", title: $title) { __typename id title } }"
}

///|
/// The example has two independently subscribed views and one editable task.
pub struct Board {
  priv cache : @cache.Cache
  priv list_op : @cache.Operation
  priv detail_op : @cache.Operation
  priv state : Map[String, Json]
}

///|
fn attach(cache : @cache.Cache) -> Board {
  let list_op = @cache.prepare(list_document()) catch {
    _ => abort("invalid list document")
  }
  let detail_op = @cache.prepare(detail_document()) catch {
    _ => abort("invalid detail document")
  }
  let state : Map[String, Json] = Map([])
  ignore(cache.watch(list_op, fn(v) { state["list"] = v.data }))
  ignore(cache.watch(detail_op, fn(v) { state["detail"] = v.data }))
  { cache, list_op, detail_op, state, }
}

///|
pub fn open_board() -> Board {
  attach(@cache.Cache::new())
}

///|
pub fn views(board : Board) -> String {
  Json::object(board.state).stringify()
}

///|
fn response_data(envelope : String, allow_partial~ : Bool) -> Json? {
  let parsed = @json.parse(envelope) catch { _ => return None }
  guard parsed is Object(obj) else { return None }
  if obj.get("errors") is Some(errors) {
    guard allow_partial &&
      errors is Array(items) &&
      !items.is_empty() &&
      items
      .iter()
      .all(fn(error) {
        error is Object(fields) && fields.get("message") is Some(String(_))
      }) else {
      return None
    }
  }
  match obj.get("data") {
    Some(Object(_) as data) => Some(data)
    _ => None
  }
}

///|
fn load_result(
  board : Board,
  operation : @cache.Operation,
  envelope : String,
) -> Bool {
  guard response_data(envelope, allow_partial=true) is Some(data) else {
    return false
  }
  board.cache.write(operation, data) catch {
    _ => return false
  }
  true
}

///|
pub fn load_list(board : Board, envelope : String) -> Bool {
  load_result(board, board.list_op, envelope)
}

///|
pub fn load_detail(board : Board, envelope : String) -> Bool {
  load_result(board, board.detail_op, envelope)
}

///|
pub fn edit_title(board : Board, title : String) -> @cache.Request {
  let doc = @cache.prepare(rename_document(), variables={ "title": Json(title) }) catch {
    _ => abort("invalid rename document")
  }
  let req = board.cache.begin(doc)
  req.optimistic({
    "rename": { "__typename": "Task", "id": "7", "title": Json(title) },
  }) catch {
    _ => abort("invalid local edit")
  }
  req
}

///|
/// This application rolls a mutation back on any GraphQL or transport error.
pub fn settle_edit(request : @cache.Request, envelope : String) -> Bool {
  if response_data(envelope, allow_partial=false) is Some(data) {
    try request.resolve(data) catch {
      _ => ()
    } noraise {
      _ => return true
    }
  }
  request.reject() catch {
    _ => ()
  }
  false
}

///|
pub fn save_board(board : Board) -> String {
  board.cache.snapshot()
}

///|
/// Only snapshots previously written by this example enter this test adapter.
pub fn restore_board(previous : String) -> Board {
  attach(
    @cache.Cache::restore(previous) catch {
      _ => abort("invalid saved board")
    },
  )
}
