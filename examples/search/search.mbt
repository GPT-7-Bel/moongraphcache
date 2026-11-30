///|
pub fn schema_query() -> String {
  @cache.FragmentSchema::introspection_query()
}

///|
pub fn search_query() -> String {
  (
    #|query Search {
    #|  results {
    #|    __typename
    #|    ...Identity
    #|    ... on Task { label: title }
    #|    ... on Person { label: name }
    #|  }
    #|}
    #|fragment Identity on Searchable { id }
  )
}

///|
pub fn rename_query() -> String {
  "mutation Rename { rename { __typename id name } }"
}

///|
/// All inputs are successful GraphQL data objects supplied by the example host.
pub fn update_search_results(
  schema_data : String,
  hits : String,
  rename : String,
) -> String {
  let schema = try! @cache.FragmentSchema::from_introspection(
    @json.parse(schema_data),
  )
  let search = try! @cache.prepare(search_query(), schema~)
  let edit = try! @cache.prepare(rename_query(), schema~)
  let cache = @cache.Cache::new()
  try! cache.write(search, @json.parse(hits))
  let before = cache.read(search)
  try! cache.write(edit, @json.parse(rename))
  let after = cache.read(search)
  let card = try! @cache.prepare_fragment(
    "fragment PersonCard on Person { id label: name }", "PersonCard",
  )
  let person = cache.read_fragment(card, type_name="Person", id="7").unwrap()
  let restored = try! @cache.Cache::restore(cache.snapshot())
  let result : Json = {
    "card": person.data,
    "before": before.data,
    "after": after.data,
    "complete": Json(before.complete() && after.complete()),
    "offline": restored.read(search).data,
  }
  result.stringify()
}
