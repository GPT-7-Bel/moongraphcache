///|
fn inspection_form() -> @cache.Operation {
  try! @cache.prepare("{ inspection { __typename siteCode status reading } }")
}

///|
pub fn finish_shift() -> String {
  let cache = @cache.Cache::new(key_fields={ "Inspection": "siteCode" })
  let form = inspection_form()
  try! cache.write(form, {
    "inspection": {
      "__typename": "Inspection",
      "siteCode": "B-12",
      "status": "recorded",
      "reading": 24,
    },
  })
  let edit = try! @cache.prepare(
    "mutation { review { __typename siteCode status } }",
  )
  let pending = cache.begin(edit)
  try! pending.optimistic({
    "review": {
      "__typename": "Inspection",
      "siteCode": "B-12",
      "status": "under review",
    },
  })
  let result : Json = {
    "visible": cache.read(form).data,
    "snapshot": Json(cache.snapshot()),
  }
  result.stringify()
}

///|
pub fn read_offline(snapshot : String) -> String {
  let restored = @cache.Cache::restore(snapshot) catch { _ => return "null" }
  restored.read(inspection_form()).data.stringify()
}
