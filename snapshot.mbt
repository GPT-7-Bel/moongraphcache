///|
/// Save confirmed field values. Pending requests and observers belong to the
/// current session. Tagged values distinguish internal references from user JSON.
pub fn Cache::snapshot(self : Cache) -> String {
  let slots = self.base.keys().to_array()
  slots.sort_by(fn(a, b) {
    if a.record == b.record {
      a.field.compare(b.field)
    } else {
      a.record.compare(b.record)
    }
  })
  let rows : Array[Json] = []
  for slot in slots {
    rows.push(
      Json::array([
        Json(slot.record),
        Json(slot.field),
        pack_cell(self.base[slot].value),
      ]),
    )
  }
  let result : Json = {
    "format": "moongraphcache/1",
    "keyFields": Json(self.key_fields),
    "cells": Json::array(rows),
  }
  canonical(result)
}

///|
fn pack_cell(cell : Cell) -> Json {
  match cell {
    Scalar(v) => ["value", v]
    Link(record) => ["ref", Json(record)]
    Items(values) => ["list", Json::array(values.map(pack_cell))]
    Embedded(fields) => {
      let object : Map[String, Json] = Map([])
      for key, v in fields {
        object[key] = pack_cell(v)
      }
      ["object", Json::object(object)]
    }
  }
}

///|
/// Restore a new cache; malformed snapshots are rejected as a whole.
pub fn Cache::restore(text : String) -> Cache raise CacheError {
  let value = @json.parse(text) catch {
    _ => raise InvalidSnapshot("invalid JSON")
  }
  guard value is Object(top) &&
    top.get("format") is Some(String("moongraphcache/1")) &&
    top.get("keyFields") is Some(Object(keys)) &&
    top.get("cells") is Some(Array(rows)) else {
    raise InvalidSnapshot("invalid header or unsupported format")
  }
  let key_fields : Map[String, String] = Map([])
  for kind, id in keys {
    guard id is String(name) else { raise InvalidSnapshot("invalid key field") }
    key_fields[kind] = name
  }
  let cache = Cache::new(key_fields~)
  let refs : Map[String, Bool] = Map([])
  let records : Map[String, Bool] = Map([])
  for row in rows {
    guard row is Array([String(record), String(field), payload]) else {
      raise InvalidSnapshot("invalid row")
    }
    let slot = { record, field, }
    guard !cache.base.contains(slot) else {
      raise InvalidSnapshot("duplicate field")
    }
    records[record] = true
    cache.base[slot] = { revision: 0L, value: unpack_cell(payload, refs), }
  }
  for record in refs.keys() {
    guard records.contains(record) else {
      raise InvalidSnapshot("dangling reference")
    }
  }
  cache
}

///|
fn unpack_cell(input : Json, refs : Map[String, Bool]) -> Cell raise CacheError {
  match input {
    Array([String("value"), value]) => Scalar(value)
    Array([String("ref"), String(record)]) => {
      refs[record] = true
      Link(record)
    }
    Array([String("list"), Array(items)]) =>
      Items(items.map(v => unpack_cell(v, refs)))
    Array([String("object"), Object(fields)]) => {
      let obj : Map[String, Cell] = Map([])
      for key, value in fields {
        obj[key] = unpack_cell(value, refs)
      }
      Embedded(obj)
    }
    _ => raise InvalidSnapshot("invalid tagged value")
  }
}
