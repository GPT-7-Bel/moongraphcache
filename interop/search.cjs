const assert = require("node:assert/strict");
const { buildSchema, graphql, parse } = require("graphql");
const { InMemoryCache } = require("@apollo/client/core");
const app = require("../_build/js/release/build/examples/search/search.js");

const schema = buildSchema(`
  schema { query: Directory mutation: Changes }
  interface Searchable { id: ID! }
  type Task implements Searchable { id: ID!, title: String! }
  type Person implements Searchable { id: ID!, name: String! }
  union Hit = Task | Person
  type Directory { results: [Hit!]! }
  type Changes { rename: Person! }
`);
const task = { __typename: "Task", id: "7", title: "Check valve" };
const person = { __typename: "Person", id: "7", name: "Lee" };
const rootValue = {
  results: () => [task, person],
  rename: () => ({ ...person, name: "Lin" }),
};
async function data(source) {
  const result = await graphql({ schema, source, rootValue });
  assert.equal(result.errors, undefined);
  return result.data;
}
async function verify() {
  const types = await data(app.schema_query());
  const hits = await data(app.search_query());
  const rename = await data(app.rename_query());
  const result = JSON.parse(app.update_search_results(
    JSON.stringify(types), JSON.stringify(hits), JSON.stringify(rename)
  ));
  const oracle = new InMemoryCache({ possibleTypes: { Searchable: ["Task", "Person"], Hit: ["Task", "Person"] } });
  const query = parse(app.search_query());
  oracle.writeQuery({ query, data: hits });
  const read = () => JSON.parse(JSON.stringify(oracle.readQuery({ query })));
  assert.deepEqual(result.before, read());
  oracle.writeFragment({ id: oracle.identify(rename.rename), fragment: parse("fragment Rename on Person { id name }"), data: rename.rename });
  assert.deepEqual(result.after, read());
  const card = oracle.readFragment({
    id: oracle.identify(rename.rename),
    fragment: parse("fragment PersonCard on Person { id label: name }"),
  });
  assert.deepEqual(result.card, { id: card.id, label: card.label });
  assert.deepEqual(result.offline, result.after);
  assert.deepEqual(result.after.results.map(hit => hit.label), ["Check valve", "Lin"]);
  assert.equal(result.complete, true);
  console.log("GraphQL schema introspection, mixed search hits, rename and offline restore passed");
}
verify().catch(error => { console.error(error); process.exitCode = 1; });
