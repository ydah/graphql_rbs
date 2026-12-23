## [Unreleased]

### Added

- `GraphqlRbs::HTTP.new(url, keep_alive: seconds)` reuses connections

### Changed

- Decoding a response is about twice as fast: error paths are built only when decoding fails. `from_h` no longer takes a path argument
- `==`, `hash` and pattern matching on generated objects no longer build a hash of every attribute
- A value that a scalar coder rejects, or that has another shape than the schema says, raises `GraphqlRbs::DecodeError` with its path. `UnknownTypename` and `UnknownEnumValue` are now subclasses of `DecodeError`

### Fixed

- `GraphqlRbs::HTTP` connects to IPv6 literal URLs such as `http://[::1]/graphql`
- `graphql-rbs` reads its files as UTF-8 when the locale's encoding is not UTF-8

## [0.1.0] - 2026-12-20

- Initial release
