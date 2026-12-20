# GitHub の公開スキーマで試した結果

作業手順書の手順 5 の記録。2026-12-20 に macOS（arm64）、Ruby 4.0.10、graphql 2.6.16、Steep 2.2.0、sorbet-static 0.6.13798 で実施した。

## 取得先

GitHub のドキュメントの「Public schema」のページ（https://docs.github.com/en/graphql/overview/public-schema）にあるリンクから、SDL を取得した。

- URL: https://docs.github.com/public/fpt/schema.docs.graphql
- 大きさ: 1,600,755 バイト、`type` の定義が 1,053 個

ファイルが大きいので、リポジトリには置かない。`bundle exec rake real_schema` が tmp/github/ にダウンロードしてから、生成と型の検査を行う。

## 操作

test/real_schema/operations/ に、手順書の 5 つの操作を置いた。

| ファイル | 内容 |
|---|---|
| viewer.graphql | ログイン中のユーザー |
| repository_issues.graphql | リポジトリと issue の connection（変数の既定値、enum のリスト、入力オブジェクトのリテラル） |
| search.graphql | 検索（union の `SearchResultItem`。Issue と PullRequest 以外は `Other` にまとまる） |
| add_star.graphql | ミューテーション `addStar`（入力オブジェクト `AddStarInput`、interface の `Starrable`） |
| fragments.graphql | 3 段に入れ子にした fragment（RepositoryCard → RepositoryBasics → OwnerCard。OwnerCard は interface の `RepositoryOwner` に対する fragment） |

## 結果

| 項目 | 結果 |
|---|---|
| 生成 | 15 ファイル（Ruby 8、RBS 7） |
| 生成にかかった時間 | 0.48〜0.57 秒（`rake real_schema` の 3 回。プロセスの起動は含まない） |
| うちスキーマの読み込み | 約 0.3 秒（`GraphQL::Schema.from_definition`。温まった状態で 3 回測定） |
| Steep 2.2.0 | エラー 0 |
| Sorbet 0.6.13798 | エラー 0 |
| good.rb の実行 | 成功 |

時間の大半は graphql-ruby が 1.6 MB の SDL を読む時間で、生成ツール自身の処理は数十ミリ秒だった。

## 見つかった問題

`AddStarInput` は、省略できる `clientMutationId` を必須の `starrableId` より前に定義している。最初の生成物では、キーワード引数をスキーマの順に並べていたため、Sorbet が「Required parameter `starrable_id` must be declared before all the optional ones」を返した。生成ツールで、必須の引数を先に並べるように直した。固定テストの mutation_inputs にも同じ並びを入れた。
