///|
/// A parsed operation with its variables bound to cache field keys.
pub struct Operation {
  priv root : String
  priv selections : Array[Field]
}

///|
priv struct Field {
  response_key : String
  storage_key : String
  children : Array[Field]?
}

///|
pub(all) suberror CacheError {
  InvalidOperation(String)
  InvalidData(String)
  ClosedRequest
  InvalidSnapshot(String)
}

///|
/// Bind a query or mutation. Documents must be valid for the caller's schema.
pub fn prepare(
  document : String,
  variables~ : Map[String, Json] = Map([]),
  operation_name? : String,
) -> Operation raise CacheError {
  let doc = @parser.parse(document) catch {
    err => raise InvalidOperation(err.to_string())
  }
  let ops = doc.operations()
  let candidates = match operation_name {
    None => ops
    Some(name) => ops.filter(fn(op) { op.name == Some(name) })
  }
  guard candidates is [op] else {
    raise InvalidOperation("select exactly one operation")
  }
  let root = match op.operation {
    Query => "ROOT_QUERY"
    Mutation => "ROOT_MUTATION"
    Subscription =>
      raise InvalidOperation("subscription operations are unsupported")
  }
  guard op.directives.is_empty() else {
    raise InvalidOperation("operation directives are unsupported")
  }
  let bound : Map[String, Json] = Map([])
  for item in op.variables {
    if variables.get(item.name) is Some(value) {
      bound[item.name] = value
    } else if item.default_value is Some(value) {
      if argument_value(value, Map([])) is Some(result) {
        bound[item.name] = result
      }
    }
    if item.var_type.is_non_null() {
      match bound.get(item.name) {
        None | Some(Null) =>
          raise InvalidOperation("missing required variable " + item.name)
        _ => ()
      }
    }
  }
  { root, selections: compile_fields(op.selections, bound), }
}

///|
fn included(
  directives : Array[@ast.Directive],
  vars : Map[String, Json],
) -> Bool raise CacheError {
  let mut keep = true
  for directive in directives {
    guard directive.name == "skip" || directive.name == "include" else {
      raise InvalidOperation("unsupported directive @" + directive.name)
    }
    guard directive.arguments is [arg] && arg.name == "if" else {
      raise InvalidOperation("directive requires if")
    }
    let flag = match argument_value(arg.value, vars) {
      Some(True) => true
      Some(False) => false
      _ => raise InvalidOperation("directive requires a Boolean")
    }
    if (directive.name == "skip" && flag) ||
      (directive.name == "include" && !flag) {
      keep = false
    }
  }
  keep
}

///|
fn compile_fields(
  selections : Array[@ast.Selection],
  vars : Map[String, Json],
) -> Array[Field] raise CacheError {
  let fields : Array[Field] = []
  for selection in selections {
    guard selection is Field(node) else {
      raise InvalidOperation("fragment selections are unsupported")
    }
    if !included(node.directives, vars) {
      continue
    }
    let args : Map[String, Json] = Map([])
    for arg in node.arguments {
      if argument_value(arg.value, vars) is Some(value) {
        args[arg.name] = value
      }
    }
    let key = if args.is_empty() {
      node.name
    } else {
      node.name + canonical(Json::object(args))
    }
    let response_key = node.field_alias.unwrap_or(node.name)
    let children = if node.selections.is_empty() {
      None
    } else {
      Some(compile_fields(node.selections, vars))
    }
    merge_field(fields, { response_key, storage_key: key, children, })
  }
  fields
}

///|
fn merge_field(
  fields : Array[Field],
  incoming : Field,
) -> Unit raise CacheError {
  for field in fields {
    if field.response_key == incoming.response_key {
      guard field.storage_key == incoming.storage_key else {
        raise InvalidOperation(
          "conflicting response key " + incoming.response_key,
        )
      }
      match (field.children, incoming.children) {
        (Some(a), Some(b)) =>
          for child in b {
            merge_field(a, child)
          }
        (None, None) => ()
        _ =>
          raise InvalidOperation(
            "conflicting selections for " + incoming.response_key,
          )
      }
      return
    }
  }
  fields.push(incoming)
}

///|
fn argument_value(value : @ast.Value, vars : Map[String, Json]) -> Json? {
  match value {
    Variable(name) => vars.get(name)
    NullVal => Some(Json::null())
    StringVal(s) | EnumVal(s) => Some(Json::string(s))
    BoolVal(b) => Some(Json::boolean(b))
    IntVal(i) => Some(Json(i))
    FloatVal(x) => Some(Json(x))
    ListVal(values) =>
      Some(
        Json::array(
          values.map(fn(v) { argument_value(v, vars).unwrap_or(Json::null()) }),
        ),
      )
    ObjectVal(pairs) => {
      let obj : Map[String, Json] = Map([])
      for pair in pairs {
        let (key, v) = pair
        if argument_value(v, vars) is Some(x) {
          obj[key] = x
        }
      }
      Some(Json::object(obj))
    }
  }
}

///|
/// Return a deep copy. JSON arrays and object maps are mutable in MoonBit.
fn copy_json(value : Json) -> Json {
  match value {
    Object(obj) => {
      let result : Map[String, Json] = Map([])
      for key, child in obj {
        result[key] = copy_json(child)
      }
      Json::object(result)
    }
    Array(items) => Json::array(items.map(copy_json))
    scalar => scalar
  }
}

///|
/// Stable argument keys ignore object member order, but preserve list order.
fn canonical(value : Json) -> String {
  match value {
    Object(obj) => {
      let keys = obj.keys().to_array()
      keys.sort()
      "{" +
      keys
      .map(fn(k) { Json::string(k).stringify() + ":" + canonical(obj[k]) })
      .join(",") +
      "}"
    }
    Array(items) => "[" + items.map(canonical).join(",") + "]"
    scalar => scalar.stringify()
  }
}
