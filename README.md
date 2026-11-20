# MoonGraphCache

MoonGraphCache is a MoonBit client library for applications that display the
same GraphQL entities in multiple views. The first use case is a task board
where a mutation must update both the list and the detail view, and a rejected
edit must restore the previous value.

The module uses the development name `local/moongraphcache`. See
[the distribution notes](SOURCES.md) for its dependency and sample provenance.
