# graphql_rbs 作業手順書

設計書（3_graphql_rbs_設計書.md）の v0.1 を実装し、ランタイムの `graphql_rbs` と生成ツールの `graphql_rbs-codegen` を RubyGems に公開するまでの手順。

| 項目 | 内容 |
|---|---|
| 対象 | v0.1 を実装する開発者 |
| 前提の文書 | 3_graphql_rbs_設計書.md |
| 使うスパイク | spikes/codegen/ |
| 最終更新日 | 2026-12-20 |

## まず覚えること

1. 実装の前に、手順 1 でスパイクを再現し、Steep と Sorbet の両方が bad.rb の誤りを 4 件ずつ報告することを確かめる
2. 生成ツールより先に、出したいコードを手で書く。Steep と Sorbet の検査でエラーがなくなってから、生成ツールにその形を出させる
3. 生成物は、同じ入力なら常に同じ文字列にする。並び順を固定し、日時や絶対パスを入れない
4. 設計書 §17 の未決事項は、実装の途中で黙って決めない。決めたら設計書を更新する

初回は「準備」から「手順 2」までを通読する。手順 3 以降は、作業している段階の節だけを開けばよい。

## 準備

### 用意するもの

| もの | 版 | 用途 |
|---|---|---|
| Ruby | 3.3（開発）、3.4 と 4.0（CI） | 設計書 §5 の対応範囲 |
| graphql | 2.6 系 | 生成ツールの照合と印字 |
| rbs / steep | 4.3.0 / 2.2.0 | 生成した RBS の構文の確認と、型の検査 |
| sorbet-static | 0.6.13798 | 型の検査。RBS コメントの対応が実験的なので、この版に固定する |

### Sorbet の設定

Sorbet に RBS コメントを読ませるには、2 つのオプションが要る。sorbet/config に書くか、コマンドに付ける。

```
--parser=prism
--enable-experimental-rbs-comments
```

このオプションがないと、Sorbet は `#:` のコメントを読まず、生成コードの型はすべて T.untyped になる。

## 手順 0：リポジトリを作る

1 つのリポジトリに、2 つの gemspec を置く。

1. `bundle gem graphql_rbs --test=rspec --ci=github --linter=rubocop --mit --changelog --no-coc` を実行する（モジュール名は `GraphqlRbs` になり、直す必要はない）
2. リポジトリの直下に graphql_rbs-codegen.gemspec を追加する。版は lib/graphql_rbs/version.rb を両方の gemspec から読む
3. 2 つの gemspec の `files` を分ける

| Gem | 含めるファイル |
|---|---|
| graphql_rbs | lib/graphql_rbs.rb、lib/graphql_rbs/ のうち codegen/ 以外、sig/、rbi/ |
| graphql_rbs-codegen | lib/graphql_rbs/codegen.rb、lib/graphql_rbs/codegen/、exe/graphql-rbs |

4. 依存を書く

```ruby
# graphql_rbs.gemspec（ランタイム）
spec.required_ruby_version = ">= 3.3"
spec.metadata["rubygems_mfa_required"] = "true"
# add_dependency は書かない。json、net/http、time は標準ライブラリで足りる

# graphql_rbs-codegen.gemspec（生成ツール）
spec.required_ruby_version = ">= 3.3"
spec.metadata["rubygems_mfa_required"] = "true"
spec.bindir = "exe"
spec.executables = ["graphql-rbs"]
spec.add_dependency "graphql_rbs", "= #{GraphqlRbs::VERSION}"
spec.add_dependency "graphql", ">= 2.5", "< 3"
spec.add_dependency "rbs", "~> 4.0"
```

5. Gemfile で両方の gemspec を読む

```ruby
gemspec name: "graphql_rbs"
gemspec name: "graphql_rbs-codegen"
gem "steep", "~> 2.2"
gem "sorbet-static", "= 0.6.13798"
```

6. `bundle exec rake` を実行し、spec と RuboCop が成功することを確かめる

完了の条件：`gem build graphql_rbs.gemspec` と `gem build graphql_rbs-codegen.gemspec` の両方が成功し、2 つの .gem に同じファイルが入っていない。

## 手順 1：スパイクを再現する

生成コードの形が、自分の環境の Steep と Sorbet でも検査できるかを確かめる。

1. spikes/codegen/ に移動し、`gem install rbs steep sorbet-static:0.6.13798` を実行する
2. `ruby -r./runtime -r./generated/actor_query app.rb` を実行し、`user MATZ admin=true joined=2026` と出ることを確かめる
3. `rbs -I sig validate` を実行し、エラーが出ないことを確かめる
4. `steep check app.rb bad.rb` を実行し、`Detected 4 problems from 1 file` と出ることを確かめる
5. 次のコマンドで Sorbet を実行し、bad.rb の 6、7、9、10 行目の 4 件と `Errors: 4` が出ることを確かめる

```sh
SORBET=$(gem contents sorbet-static | grep -m1 "libexec/sorbet$")
$SORBET --parser=prism --enable-experimental-rbs-comments --no-config \
  runtime.rb generated/actor_query.rb app.rb bad.rb
```

6. 試しに generated/actor_query.rb の `#: String` と `attr_reader :name` を 1 行にまとめ（`attr_reader :name #: String`）、Sorbet を実行し直す。「Argument does not have asserted type」が出ることを見てから元に戻す

完了の条件：上の出力がすべて得られる。手順 6 のエラーも再現できる（設計書 §3 で、生成コードの書き方を決めた理由である）。

## 手順 2：型の検査のテストを先に作る

生成ツールより先に、生成物の形を固定するテストを作る。

1. test/typecheck/cases/<ケース名>/ を作り、次のファイルを置く

| ファイル | 中身 |
|---|---|
| schema.graphql | 入力のスキーマ |
| operations/*.graphql | 入力の操作 |
| expected/ruby/、expected/rbs/ | 期待する生成物。最初はスパイクを元に手で書く |
| good.rb | 正しい使い方。エラーが 0 件であるべきもの |
| bad.rb | 誤りを入れた使い方 |
| expected_errors.yml | bad.rb で報告されるべき行と、Steep と Sorbet それぞれのメッセージの一部 |

2. 最初のケースとして、スパイクの内容（union、enum、fragment、カスタムスカラー）を移す
3. Rake のタスク `typecheck` を作る。ケースごとに Steep と Sorbet を実行し、出力を解析して expected_errors.yml と比べる
4. CI に `typecheck` のジョブを追加する。Sorbet は Gemfile で固定した版を使う
5. 週 1 回、`gem "sorbet-static"` の版の固定を外した Gemfile で同じジョブを動かすワークフローを作る（Sorbet の RBS コメントの変化に早く気づくため）

完了の条件：手で書いた期待値に対して、`rake typecheck` が成功する。

## 手順 3：ランタイムを作る

| 順 | 作るもの | 完了の条件 |
|---|---|---|
| 1 | `GraphqlRbs::Object` | `to_h`、`==`、`deconstruct_keys` が動き、インスタンスが凍結される |
| 2 | エラーのクラス | `ResponseError`、`HTTPError`、`DecodeError`、`UnknownTypename` |
| 3 | `GraphqlRbs::Client` と `GraphqlRbs::HTTP` | 実在の公開 GraphQL API に、クエリを送って応答の Hash を受け取れる |
| 4 | `GraphqlRbs::Scalars` | ISO8601Time、ISO8601Date、BigDecimal、Passthrough。それぞれ必要なライブラリを自分で読み込む |
| 5 | `GraphqlRbs::NULL` | 明示の null として変数に入り、JSON では `null` になる |
| 6 | ランタイムの sig/ と rbi/ | 生成コードを検査するときに、ランタイムの型が解決される |

### 3.1 GraphqlRbs::Object

スパイクの runtime.rb を出発点にする。メソッドの型は、Sorbet の文法（メソッドは前の行に `#: (...) -> T`、属性は前の行に `#: T`）で書く。

### 3.3 GraphqlRbs::HTTP

1. Net::HTTP で、本文に `{"query", "operationName", "variables"}` の JSON を入れて POST する
2. `Accept` ヘッダーに `application/graphql-response+json, application/json` を入れる（GraphQL over HTTP の仕様に合わせる）
3. ヘッダーは、送るたびに Proc を呼んで作る。トークンの更新に対応するため
4. 応答の本文が JSON で、`data` か `errors` を持っていれば、状態コードが 4xx でもその Hash を返す。そうでなければ `HTTPError` を上げる
5. 再試行はしない。必要なら利用者が `Client` を包んで実装する

## 手順 4：生成ツールを作る

設計書 §9 の流れの順に作る。各段階の出力を、手順 2 の期待値と比べられるようにしておく。

| 順 | 作るもの | 完了の条件 |
|---|---|---|
| 1 | Config | 設定ファイルの必須項目（schema、documents、namespace、output）がなければエラーにする |
| 2 | SchemaLoader | SDL は `GraphQL::Schema.from_definition`、introspection の JSON は `GraphQL::Schema.from_introspection` で読める |
| 3 | DocumentLoader | パターンに合うファイルを集め、エラーにファイル名と行を付けられる |
| 4 | Validator | `schema.validate(document)` のエラーと、独自の規則（操作名の必須、名前の重複、スカラーのコーデック）を一覧にする |
| 5 | Transformer | union と interface の選択セットに `__typename` を追加し、印字した文書を返す |
| 6 | IR | 選択セットごとの型の木を作る。具象型ごとにフィールドを合わせ、`@include` と `@skip` のフィールドを null を許す型にする |
| 7 | Naming | 設計書 §7 の規則。予約された名前に `_` を付けて警告し、snake_case の重複をエラーにする |
| 8 | RubyEmitter | 手順 2 の期待値と同じ Ruby を出す |
| 9 | RbsEmitter | 手順 2 の期待値と同じ RBS を出し、rbs gem で構文を確かめる |
| 10 | Writer | 一時ファイルに書いてから置き換える。`check` では差分を表示して終了コード 1 で終わる |
| 11 | CLI | `graphql-rbs generate`、`graphql-rbs check`、`graphql-rbs schema fetch` |

### 4.5 Transformer

1. graphql-ruby の AST は変更できないので、`GraphQL::Language::Visitor` で、選択セットを書き換えた新しいノードを返す
2. 選択セットの親の型が union か interface なら、先頭に `__typename` のフィールドを入れる。すでにあれば入れない
3. 変換した文書を `to_query_string` で印字し、`DOCUMENT` 定数の中身にする

### 4.6 IR

1. 操作のルート型から始め、フィールドごとに `get_field` で定義を取り、`type` を `non_null?`、`list?`、`unwrap` で分解する
2. 名前付き fragment は、使う場所で中身を展開しつつ、どの fragment から来たフィールドかを覚えておく（モジュールの `include` と `# @override` に使う）
3. 親の型が union か interface なら、`schema.possible_types` の具象型ごとに、型の条件が合うフィールドだけを集めたクラスを作る
4. 型の条件のないインライン fragment（`... @include(if: $x) { ... }`）は、親と同じ型として扱う

### 4.8 RubyEmitter

1. ファイルの先頭に `# typed: true` と、元の `.graphql` の相対パスを書いた「DO NOT EDIT」の行を置く
2. 属性は `#: T` の行と `attr_reader` の行の 2 行で書く
3. fragment のモジュールには `# @interface` を付け、メソッドは `# @abstract`、`#: -> T`、`def name = super` の 3 行で書く
4. fragment を含むクラスの属性には、`# @override` を付ける
5. 出力を `ruby -c` で検査し、構文の誤りがないことを確かめる

## 手順 5：実在のスキーマで試す

1. GitHub の GraphQL API の公開スキーマ（SDL）を取得する【要確認：取得先の URL を、作業する時点の GitHub のドキュメントで確かめる】
2. 次の 5 つの操作を書く：ログイン中のユーザー、リポジトリと issue の connection、検索（union の結果）、ミューテーション 1 つ、fragment を 3 段に入れ子にしたもの
3. `graphql-rbs generate` を実行し、かかった時間を記録する
4. 生成物を Steep と Sorbet で検査する
5. 結果を docs/real-schema.md に残す

## 手順 6：リリースする

2 つの Gem は、常に同じ版で出す。生成ツールは、同じ版のランタイムに依存する（`= 版`）。

1. README に、使い方（設計書 §6.1）、Sorbet のオプション、対応する版の表、v0.1 の制約を書く
2. CHANGELOG.md に変更点を書く
3. lib/graphql_rbs/version.rb の版を `0.1.0` にする
4. RubyGems.org で、2 つの Gem の両方に GitHub Actions からの公開（Trusted Publishing）を設定する
5. リリースのワークフローで、`graphql_rbs` を先に、`graphql_rbs-codegen` をあとに `gem push` する（生成ツールの依存先が先に公開されている必要があるため）
6. `gem install graphql_rbs-codegen -v 0.1.0` で、ランタイムも一緒に入ることを確かめる

rubygems/release-gem は `rake release` を使い、1 つのリポジトリに 1 つの Gem を前提にしている。2 つの gemspec を公開する場合は、Trusted Publishing の資格情報を別の方法で設定する。rubygems/configure-rubygems-credentials を使う方法などがあるが、作る時点のドキュメントで確かめる【要確認】。

## 困ったとき

| 症状 | 直し方 |
|---|---|
| Sorbet が「Argument does not have asserted type」を出し、属性のメソッドもないことになる | `attr_reader :x #: T` と 1 行に書いている。型を前の行に `#: T` で書く |
| Sorbet が「Using a method signature on an accessor is not allowed」を出す | `attr_reader` の前の行に `#: -> T` と書いている。`#: T` にする |
| Sorbet が「must contain only a forwarding super call」を出す | `# @abstract` のメソッドの本体が空になっている。`def name = super` にする |
| Sorbet で enum の型が T.untyped になる、エラー 3551 が出る | 文字列のリテラル型を使っている。enum は生成クラスにする |
| Sorbet が `#:` のコメントを何も読まない | `--parser=prism` と `--enable-experimental-rbs-comments` が設定されていない |
| Steep が fragment のメソッドを「does not have method」と言う | `.rbs` のモジュールに `attr_reader` がない、またはクラスに `include` がない |
| 実行時に `undefined method 'iso8601' for class Time` | スカラーのコーデックが `require "time"` をしていない |
| `UnknownTypename` が出る | union か interface の選択セットに `__typename` が入っていない。Transformer を確かめる |
| `@include` を付けたフィールドで DecodeError | そのフィールドを null を許す型にし、`fetch` でなく `[]` で読む |
| 別のマシンで `graphql-rbs check` が差分を出す | 生成物に、Hash の順序、日時、絶対パスが入っている。相対パスにし、並び順を固定する |

## 記録の残し方

| 記録 | 置き場所 |
|---|---|
| 未決事項の決定 | 設計書 §17 |
| 実在のスキーマでの結果 | docs/real-schema.md |
| Sorbet の版を上げたときの確認結果 | CHANGELOG.md |
| 対応する版の表 | README |
