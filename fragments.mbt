///|
priv struct SelectionPlan {
  common : Array[Field]
  by_type : Map[String, Array[Field]]
}

///|
fn SelectionPlan::fields(self : SelectionPlan, kind : String?) -> Array[Field] {
  match kind {
    Some(name) => self.by_type.get_or_default(name, self.common)
    None => self.common
  }
}

///|
/// A discriminator must come from the response key selected by the document.
/// Clients can alias __typename, including inside nested lists.
fn SelectionPlan::response_type(
  self : SelectionPlan,
  data : Map[String, Json],
) -> String? {
  for field in self.common {
    if field.storage_key == "__typename" &&
      data.get(field.response_key) is Some(String(name)) {
      return Some(name)
    }
  }
  None
}

///|
priv struct FragmentCompiler {
  definitions : Map[String, @ast.FragmentDef]
  variables : Map[String, Json]
  possible_types : Map[String, Array[String]]
  shared_children : Map[String, Array[(Array[@ast.Selection], SelectionPlan)]]
}

///|
fn FragmentCompiler::new(
  fragments : Array[@ast.FragmentDef],
  variables : Map[String, Json],
  possible_types : Map[String, Array[String]],
) -> FragmentCompiler raise CacheError {
  let definitions = Map([])
  for fragment in fragments {
    guard !definitions.contains(fragment.name) else {
      raise InvalidOperation("duplicate fragment " + fragment.name)
    }
    definitions[fragment.name] = fragment
  }
  { definitions, variables, possible_types, shared_children: Map([]), }
}

///|
/// Check references before binding directives. A skipped edge can still form
/// a cycle; following fields matters when a cycle crosses into a child object.
fn FragmentCompiler::validate(
  self : FragmentCompiler,
  selections : Array[@ast.Selection],
  active : Map[String, Bool],
  done : Map[String, Bool],
) -> Unit raise CacheError {
  for selection in selections {
    match selection {
      Field(node) => self.validate(node.selections, active, done)
      InlineFragment(node) => self.validate(node.selections, active, done)
      FragmentSpread(spread) => {
        guard !active.contains(spread.name) else {
          raise InvalidOperation("fragment cycle through " + spread.name)
        }
        if done.contains(spread.name) {
          continue
        }
        guard self.definitions.get(spread.name) is Some(fragment) else {
          raise InvalidOperation("unknown fragment " + spread.name)
        }
        guard fragment.directives.is_empty() else {
          raise InvalidOperation(
            "unsupported directive on fragment " + spread.name,
          )
        }
        active[spread.name] = true
        self.validate(fragment.selections, active, done)
        active.remove(spread.name)
        done[spread.name] = true
      }
    }
  }
}

///|
/// Collect each field with the concrete runtime names on which it can appear.
/// Nested type conditions intersect. A field starts a new object scope when
/// its own children are compiled.
priv struct ConditionalField {
  node : @ast.FieldNode
  types : Array[String]?
}

///|
fn FragmentCompiler::narrow(
  self : FragmentCompiler,
  current : Array[String]?,
  condition : String?,
) -> Array[String]? {
  guard condition is Some(name) else { return current }
  let concrete = self.possible_types.get_or_default(name, [name])
  match current {
    None => Some(concrete)
    Some(parent) => Some(parent.filter(kind => concrete.contains(kind)))
  }
}

///|
fn FragmentCompiler::collect(
  self : FragmentCompiler,
  selections : Array[@ast.Selection],
  types : Array[String]?,
  visited : Map[String, Array[Array[String]?]],
  out : Array[ConditionalField],
) -> Unit raise CacheError {
  if types is Some([]) {
    return
  }
  for selection in selections {
    match selection {
      Field(node) =>
        if included(node.directives, self.variables) {
          out.push({ node, types, })
        }
      InlineFragment(node) =>
        if included(node.directives, self.variables) {
          self.collect(
            node.selections,
            self.narrow(types, node.type_condition),
            visited,
            out,
          )
        }
      FragmentSpread(spread) => {
        if !included(spread.directives, self.variables) {
          continue
        }
        let fragment = self.definitions[spread.name]
        let narrowed = self.narrow(types, Some(fragment.type_condition))
        let scopes = visited.get_or_init(spread.name, () => [])
        if scopes.contains(narrowed) {
          continue
        }
        scopes.push(narrowed)
        self.collect(fragment.selections, narrowed, visited, out)
      }
    }
  }
}

///|
fn FragmentCompiler::compile(
  self : FragmentCompiler,
  selections : Array[@ast.Selection],
) -> SelectionPlan raise CacheError {
  let fields = []
  self.collect(selections, None, Map([]), fields)
  let kinds : Map[String, Bool] = Map([])
  for field in fields {
    if field.types is Some(names) {
      for name in names {
        kinds[name] = true
      }
    }
  }
  let common = self.compile_for(fields, None)
  let by_type = Map([])
  for kind in kinds.keys() {
    by_type[kind] = self.compile_for(fields, Some(kind))
  }
  { common, by_type, }
}

///|
priv struct FieldGroup {
  key : String
  selections : Array[@ast.Selection]
}

///|
/// Reuse the subtree when aliases, named spreads or runtime types select the
/// same child fields. Variables and the fragment registry are operation-local.
fn FragmentCompiler::children(
  self : FragmentCompiler,
  group : FieldGroup,
) -> SelectionPlan? raise CacheError {
  if group.selections.is_empty() {
    return None
  }
  let candidates = self.shared_children.get_or_init(group.key, () => [])
  for pair in candidates {
    let (selections, plan) = pair
    if selections == group.selections {
      return Some(plan)
    }
  }
  let plan = self.compile(group.selections)
  candidates.push((group.selections, plan))
  Some(plan)
}

///|
fn FragmentCompiler::field_key(
  self : FragmentCompiler,
  node : @ast.FieldNode,
) -> String {
  let args : Map[String, Json] = Map([])
  for arg in node.arguments {
    if argument_value(arg.value, self.variables) is Some(value) {
      args[arg.name] = value
    }
  }
  if args.is_empty() {
    node.name
  } else {
    node.name + canonical(Json::object(args))
  }
}

///|
/// Group by response name only after type dispatch: unrelated types can
/// legitimately use the same alias for different fields.
fn FragmentCompiler::compile_for(
  self : FragmentCompiler,
  candidates : Array[ConditionalField],
  kind : String?,
) -> Array[Field] raise CacheError {
  let groups : Map[String, FieldGroup] = Map([])
  for candidate in candidates {
    if candidate.types is Some(names) {
      guard kind is Some(name) && names.contains(name) else { continue }
    }
    let node = candidate.node
    let name = node.field_alias.unwrap_or(node.name)
    let key = self.field_key(node)
    if groups.get(name) is Some(group) {
      guard group.key == key &&
        group.selections.is_empty() == node.selections.is_empty() else {
        raise InvalidOperation("conflicting selections for " + name)
      }
      group.selections.append(node.selections)
    } else {
      groups[name] = { key, selections: node.selections.copy(), }
    }
  }
  let result = []
  for name, group in groups {
    let children = self.children(group)
    result.push({ response_key: name, storage_key: group.key, children, })
  }
  result
}
