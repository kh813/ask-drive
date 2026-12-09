# セキュリティチェックリスト

AskDrive の脆弱性を点検するときの ToDo リストです（仕様書 9.6 節）。リリースの前と、入力を受け付ける箇所（フォーム・ルート・LiveView のイベント・アップロード）を追加・変更したときに、上から順に確認します。

自動で確かめられる項目は `test/ask_drive_web/security_test.exs` のテストにしてあり、ID（S-xx）でこの表と対応します。

## 1. まず実行するコマンド（5 分）

```bash
mix test --only security          # この表の S-01〜S-10 のテスト
mix hex.audit                     # 依存ライブラリの脆弱性勧告（ネットワークが必要）。1 件でもあれば S-11 へ
mix test                          # 権限（N-618〜N-623）や合言葉などのテストを含む全テスト
```

`mix hex.audit` が「No retired or security advisory packages found」でなければ、該当するライブラリを `mix deps.update <名前>` で上げてから全テストを実行します（上げられないときは、影響と理由をこの文書の「受け入れているリスク」に書きます）。

## 2. 項目

| ID | 項目 | 確認方法 |
|---|---|---|
| S-01 | **セキュリティヘッダー**: すべての画面に `Content-Security-Policy`（`frame-ancestors 'self'`・`object-src 'none'`・`base-uri 'self'`）、`X-Frame-Options: SAMEORIGIN`、`X-Content-Type-Options: nosniff` が付く。HTTPS で自前の証明書のときは HSTS | `security_test.exs`（S-01）、HSTS は `ssl_test.exs` |
| S-02 | **セッション**: Cookie は HttpOnly・SameSite=Lax、HTTPS では Secure。ログイン・昇格でセッション ID を作り直す（N-611）。署名鍵（`SECRET_KEY_BASE`）は公開された値・短い値では起動しない（N-624） | `security_test.exs`（S-02） |
| S-03 | **CSRF**: POST のフォーム（LDAP ログイン・昇格・合言葉・窓口の昇格）は CSRF トークンがなければ拒否。LiveView の Socket は CSRF トークンがなければセッションを読まない | `security_test.exs`（S-03） |
| S-04 | **オープンリダイレクト**: ログイン後の戻り先（`return_to`）・言語の切り替え後の戻り先（Referer）・Google ログインの戻り先は、このサイト内のパスだけ（`//host`・`/\host`・完全な URL は拒否） | `security_test.exs`（S-04）、`auth_controller_test.exs` |
| S-05 | **認証・認可**: 管理画面（`/admin`・`/:app/admin`）・証明書のダウンロードは、ログインしていない人・管理者でない人を入れない。無効にしたアカウントのセッションは使えない。開いたままの管理画面も操作のたびに権限を確かめる（N-618、N-620、N-622） | `security_test.exs`（S-05）、`admin_desk_scope_test.exs`、`admin_access_test.exs`、`app_admin_access_test.exs`、`multi_app_test.exs` |
| S-06 | **総当たり対策**: LDAP ログイン・全体管理の昇格・窓口の昇格・合言葉・セットアップコードの入力ミスに回数制限とロック（N-615、N-619）。パスワードの照合は定数時間（N-614） | `security_test.exs`（S-06）、`ldap_login_test.exs`、`setup_test.exs`、`test/ask_drive/accounts/` |
| S-07 | **XSS**: 利用者の入力・文書の本文・AI の要約は必ずエスケープしてから表示する。`Phoenix.HTML.raw` を使う箇所は、中身を自分でエスケープしている（`SummaryMarkdown`・`excerpt_html`）。AI の要約からリンク・画像・タグを作らない | `security_test.exs`（S-07）。新しく `raw` を使うときはレビュー |
| S-08 | **入力の大きさ**: チャットの質問は 2,000 文字まで（F-440、サーバー側でも拒否）。アップロードにはすべて `max_file_size` | `security_test.exs`（S-08） |
| S-09 | **インジェクション**: SQL はパラメータで渡す（値を文字列に埋め込まない。例外は確認済みの `backup.ex`・`updates/temp_repo.ex`）。FTS5 の検索語は記号を除いてから渡す。LIKE のワイルドカードはエスケープ。LDAP の検索は `:eldap` のフィルタ関数で組み立てる（文字列にしない）。外部コマンドは `System.cmd` に引数のリストで渡す（シェルを通さない）。利用者の入力から atom を作らない | `security_test.exs`（S-09） |
| S-10 | **秘密の値**: API キー・シークレット・鍵・Webhook はスキーマで redact し、ログ・エラーに出さない（N-621）。`.env.prod`・`setup_code`・鍵・DB をリポジトリに入れない | `security_test.exs`（S-10） |
| S-11 | **依存ライブラリ**: `mix hex.audit` で勧告が 0 件 | `mix hex.audit`（手動。ネットワークが必要） |
| S-12 | **新しい入力の追加**: 新しいルート・フォーム・LiveView のイベントを足したら、上の S-03〜S-09 のどれに当たるかを確かめ、`security_test.exs` か該当するテストに 1 件足す | レビュー |

## 3. 受け入れているリスク（意図した設計）

テストでは確かめず、理由があってそのままにしているものです。変えるときは仕様書と合わせて見直します。

- **LiveView の `check_origin: false`**（`config/runtime.exs`）: 社内では IP アドレス・ホスト名・`localhost`・ゲートウェイなど、いくつもの名前で開かれるため。Socket はページの CSRF トークンがなければセッションを読まない（S-03）ので、ほかのサイトからログイン中の画面を操作することはできない。
- **ログアウトと管理者権限の解除を GET で受け付ける**（`/logout`・`/admin/release`・`/:app/admin/release`・`/admin/reauth`）: ほかのサイトのリンクで、ログアウトさせられることはある（データを変えたり、権限を得たりはできない）。
- **アカウントごとのロック**（S-06）: 他人のメールアドレスで 5 回失敗すると、その人が 15 分ログインできなくなる。総当たりを止めるのを優先している（F-1305）。
- **LDAP のパスワードを 24 時間覚える**（F-1311）: Google でパスワードを変えても、古いパスワードで 24 時間はログインできる。
- **セッションの Cookie は署名のみ（暗号化しない）**: 中身は利用者の ID・昇格の時刻・合言葉の確認用の値で、利用者自身のもの。書き換えは署名で防ぐ。

## 4. 点検の記録

| 日付 | 内容 |
|---|---|
| 2026-12-07 | 複数の窓口・同時アクセスに向けた点検（ToDo Phase 43） |
| 2026-12-09 | 入力を受け付ける箇所の点検（ToDo Phase 44）。署名鍵の既定値（N-624）、質問の長さ（F-440）、言語の切り替えの戻り先・CSP（N-625）、依存ライブラリの勧告 11 件（`phoenix_live_view` の `on_mount` を飛ばせる問題を含む）を修正し、このチェックリストとテストを追加 |
