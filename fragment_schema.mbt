///|
/// Runtime type information needed to match interface and union fragments.
pub struct FragmentSchema {
  priv query_type : String
  priv mutation_type : String?
  priv possible_types : Map[String, Array[String]]
}

///|
/// Build a type map manually when the application does not use introspection.
pub fn FragmentSchema::new(
  query_type~ : String = "Query",
  mutation_type~ : String? = Some("Mutation"),
  possible_types~ : Map[String, Array[String]] = Map([]),
) -> FragmentSchema {
  let copied : Map[String, Array[String]] = Map([])
  for name, concrete in possible_types {
    copied[name] = concrete.copy()
  }
  { query_type, mutation_type, possible_types: copied, }
}

///|
/// The `data` object of this query can be passed to from_introspection.
pub fn FragmentSchema::introspection_query() -> String {
  (
    #|query CacheFragmentTypes {
    #|  __schema {
    #|    queryType { name }
    #|    mutationType { name }
    #|    types { kind name possibleTypes { name } }
    #|  }
    #|}
  )
}

///|
fn type_name(value : Json, location : String) -> String raise CacheError {
  guard value is Object(obj) &&
    obj.get("name") is Some(String(name)) &&
    name != "" else {
    raise InvalidOperation("expected a named type at " + location)
  }
  name
}

///|
/// Parse the data of a successful introspection result. Requiring complete
/// memberships prevents missing schema data from silently hiding fields.
pub fn FragmentSchema::from_introspection(
  data : Json,
) -> FragmentSchema raise CacheError {
  guard data is Object(obj) && obj.get("__schema") is Some(Object(schema)) else {
    raise InvalidOperation("expected __schema in introspection data")
  }
  guard schema.get("queryType") is Some(query) else {
    raise InvalidOperation("missing __schema.queryType")
  }
  let query_type = type_name(query, "queryType")
  let mutation_type = match schema.get("mutationType") {
    Some(Null) => None
    Some(value) => Some(type_name(value, "mutationType"))
    None => raise InvalidOperation("missing __schema.mutationType")
  }
  guard schema.get("types") is Some(Array(entries)) else {
    raise InvalidOperation("missing __schema.types")
  }
  let kinds : Map[String, String] = Map([])
  let possible_types : Map[String, Array[String]] = Map([])
  for entry in entries {
    let name = type_name(entry, "types")
    guard entry is Object(item) && item.get("kind") is Some(String(kind)) else {
      raise InvalidOperation("missing type kind for " + name)
    }
    guard !kinds.contains(name) else {
      raise InvalidOperation("duplicate introspection type " + name)
    }
    kinds[name] = kind
    if kind == "INTERFACE" || kind == "UNION" {
      guard item.get("possibleTypes") is Some(Array(members)) else {
        raise InvalidOperation("missing possibleTypes for " + name)
      }
      let concrete = []
      for concrete_type in members {
        let member_name = type_name(concrete_type, name + ".possibleTypes")
        if concrete.contains(member_name) {
          raise InvalidOperation(
            "duplicate member " + member_name + " of " + name,
          )
        }
        concrete.push(member_name)
      }
      possible_types[name] = concrete
    }
  }
  guard kinds.get(query_type) == Some("OBJECT") else {
    raise InvalidOperation("invalid query root " + query_type)
  }
  if mutation_type is Some(name) && kinds.get(name) != Some("OBJECT") {
    raise InvalidOperation("invalid mutation root " + name)
  }
  for name, members in possible_types {
    for concrete_type in members {
      if kinds.get(concrete_type) != Some("OBJECT") {
        raise InvalidOperation(
          "invalid concrete type " + concrete_type + " for " + name,
        )
      }
    }
  }
  { query_type, mutation_type, possible_types, }
}
