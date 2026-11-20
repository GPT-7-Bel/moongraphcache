# Sources and distribution

The cache, application scenarios and test data are original work, under the
root MIT license. The module resolves the GraphQL parser and AST from
[`eisem/moon_graphql` 0.1.1](https://mooncakes.io/docs/eisem/moon_graphql@0.1.1).
Its [upstream repository and license](https://github.com/Eisem/moon_graphql)
identify it as Apache-2.0. It is a registry dependency. Its source, build
outputs and upstream test fixtures are not vendored here.

GraphQL operation semantics follow the [GraphQL specification](https://spec.graphql.org/September2025/).
[Apollo Client's normalized cache](https://www.apollographql.com/docs/react/caching/overview)
and [optimistic updates](https://www.apollographql.com/docs/react/performance/optimistic-ui)
are behavioral references. This project is an independent implementation.
