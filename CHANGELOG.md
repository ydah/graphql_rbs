## [Unreleased]

## [0.1.0] - 2026-12-20

First release of the two gems, `graphql_rbs` (runtime) and `graphql_rbs-codegen` (generator).

- `graphql-rbs generate` turns `.graphql` queries and mutations into Ruby with Sorbet RBS comments and matching `.rbs` signatures for Steep, from one intermediate representation.
- Supports objects, scalars, enums, lists, nullability, unions, interfaces, named and inline fragments, aliases, `@include` and `@skip`, input objects, and custom scalars with configurable coders.
- Validates operations against the schema (SDL or introspection JSON) with graphql-ruby and reports `file:line:column` errors.
- `graphql-rbs check` exits 1 with a diff when generated files are out of date. `graphql-rbs schema fetch` saves a schema by introspection.
- The runtime depends only on the standard library. It includes `GraphqlRbs::HTTP` (Net::HTTP), frozen value objects with pattern matching, `GraphqlRbs::NULL` for explicit nulls, and the ISO8601Time, ISO8601Date, BigDecimal and Passthrough coders. It ships its types in `sig/` (Steep) and `rbi/` (Sorbet).
- Type-checked in CI with Steep 2.2.0 and sorbet-static 0.6.13798 (`--parser=prism --enable-experimental-rbs-comments`). A weekly job runs the latest Sorbet.
