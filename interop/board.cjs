const assert = require("node:assert/strict");
const http = require("node:http");
const { buildSchema, graphql, parse } = require("graphql");
const { InMemoryCache } = require("@apollo/client/core");
const board = require("../_build/js/release/build/examples/board/board.js");

const schema = buildSchema(
  "type Task { id: ID!, title: String!, note: String } " +
  "type Query { tasks: [Task!]!, task(id: ID!): Task } " +
  "type Mutation { rename(id: ID!, title: String!): Task! }"
);
const task = { id: "7", title: "Draft", note: "Check the drawings" };
let noteAvailable = true;
const resolvers = {
  tasks: () => [task],
  task: ({ id }) => id === task.id ? {
    ...task,
    note() {
      if (!noteAvailable) throw new Error("Note service unavailable");
      return task.note;
    }
  } : null,
  rename: ({ id, title }) => {
    if (id !== task.id || !title.trim()) throw new Error("Invalid edit");
    task.title = title.trim();
    return task;
  }
};

function graphqlServer() {
  return http.createServer(async (req, res) => {
    if (req.method !== "POST" || req.url !== "/graphql") {
      res.writeHead(404).end();
      return;
    }
    try {
      const chunks = [];
      for await (const chunk of req) chunks.push(chunk);
      const { query, variables } = JSON.parse(Buffer.concat(chunks).toString("utf8"));
      const result = await graphql({ schema, source: query, variableValues: variables, rootValue: resolvers });
      res.writeHead(200, { "content-type": "application/json" }).end(JSON.stringify(result));
    } catch {
      res.writeHead(400).end();
    }
  });
}

async function run() {
  const server = graphqlServer();
  await new Promise((resolve, reject) => server.once("error", reject).listen(0, "127.0.0.1", resolve));
  const endpoint = "http://127.0.0.1:" + server.address().port + "/graphql";
  const send = async (query, variables = {}) => {
    const response = await fetch(endpoint, {
      method: "POST", headers: { "content-type": "application/json" },
      body: JSON.stringify({ query, variables })
    });
    assert.equal(response.status, 200);
    return response.json();
  };
  try {
    let client = board.open_board();
    let reference = new InMemoryCache();
    const list = parse(board.list_document());
    const detail = parse(board.detail_document());
    const fragment = parse("fragment Title on Task { __typename id title }");
    const update = (cache, entity) => cache.writeFragment({
      id: cache.identify(entity), fragment, data: entity
    });
    const check = (stage, expected, expectedNote = "Check the drawings") => {
      const actual = JSON.parse(board.views(client));
      const oracle = {
        list: reference.readQuery({ query: list, optimistic: true }),
        detail: reference.readQuery({ query: detail, optimistic: true })
      };
      assert.deepEqual(actual, JSON.parse(JSON.stringify(oracle)));
      assert.equal(actual.list.tasks[0].title, expected);
      assert.equal(actual.detail.task.title, expected);
      assert.equal(actual.detail.task.note, expectedNote);
      console.log(stage + " | list=" + JSON.stringify(expected) + " detail=" + JSON.stringify(expected));
    };
    const listResult = await send(board.list_document());
    const detailResult = await send(board.detail_document());
    assert.equal(board.load_list(client, JSON.stringify(listResult)), true);
    assert.equal(board.load_detail(client, JSON.stringify(detailResult)), true);
    reference.writeQuery({ query: list, data: listResult.data });
    reference.writeQuery({ query: detail, data: detailResult.data });
    check("Loaded from GraphQL over HTTP", "Draft");

    const rename = async (title, accepted, confirmedTitle) => {
      const id = "edit:" + title;
      const pending = board.edit_title(client, title);
      reference.recordOptimisticTransaction(
        layer => update(layer, { __typename: "Task", id: "7", title }), id
      );
      check("Local edit visible", title);
      const response = await send(board.rename_document(), { title });
      assert.equal(board.settle_edit(pending, JSON.stringify(response)), accepted);
      if (accepted) {
        assert.ok(response.data.rename);
        update(reference, response.data.rename);
      } else {
        assert.ok(response.errors.length);
      }
      reference.removeOptimistic(id);
      check(accepted ? "Server confirmed" : "Server rejected", confirmedTitle);
    };
    await rename("  Reviewed  ", true, "Reviewed");
    await rename(" ", false, "Reviewed");

    const pending = board.edit_title(client, "unconfirmed");
    const saved = board.save_board(client);
    assert.equal(board.settle_edit(pending, "{}"), false);
    client = board.restore_board(saved);
    reference = new InMemoryCache().restore(reference.extract(false));
    check("Restored offline from confirmed data", "Reviewed");

    noteAvailable = false;
    const partial = await send(board.detail_document());
    assert.deepEqual(partial.errors[0].path, ["task", "note"]);
    assert.equal(board.load_detail(client, JSON.stringify(partial)), true);
    reference.writeQuery({ query: detail, data: partial.data });
    check("Field error preserves usable query data", "Reviewed", null);
    const before = board.views(client);
    const invalid = await send("{ unknownField }");
    assert.equal(board.load_detail(client, JSON.stringify(invalid)), false);
    assert.equal(board.views(client), before);
    assert.equal(board.load_detail(client, JSON.stringify({ ...partial, errors: "malformed" })), false);
    const nextEdit = board.edit_title(client, "Tentative");
    assert.equal(board.settle_edit(nextEdit, JSON.stringify({
      errors: [{ message: "Edit rejected" }],
      data: { rename: { __typename: "Task", id: "7", title: "Tentative" } }
    })), false);
    assert.equal(board.views(client), before);

    noteAvailable = true;
    const retry = await send(board.detail_document());
    assert.equal(board.load_detail(client, JSON.stringify(retry)), true);
    reference.writeQuery({ query: detail, data: retry.data });
    check("Retried query restores the note", "Reviewed");
  } finally {
    await new Promise(resolve => server.close(resolve));
  }
}

run().catch(error => { console.error(error); process.exitCode = 1; });
