# AskDrive Roadmap & Future Concepts

This document outlines planned improvements, future concepts, and the technical roadmap for AskDrive.

---

## Current Version: `0.2.27` (MVP: Minimum Viable Product)
- **License**: Changed to [Apache License 2.0](LICENSE) (from MIT) with [NOTICE](NOTICE) file.
- **Prototype (v0.1.x) to MVP (v0.2.0)**: The core feature set has matured from the initial prototype phase into an operational Minimum Viable Product for enterprise internal deployments.
- **Multi-lingual Support (i18n)**: English (default) & Japanese (`en` / `ja`) with browser `Accept-Language` auto-detection and UI switcher. The admin screens (desk and platform) are fully available in English (v0.1.41, Gettext with English source strings); text recorded by background work (batch, health check, certificate renewal, updater) stays Japanese.
- **Multi-app Desk Portal**: Departmental multi-desk routing (`/`, `/:app`, `/:app/admin`).
- **Clear Admin Navigation**: A desk's admin link is named after the desk ("Manage IT-Support"); Platform Admin sits with the admin-mode badge and Release on the right, and each admin screen states whether it applies to one desk or all desks.
- **Google Drive Sync & Ingestion Pipeline**: OAuth & Service Account, OCR & text vector extraction using Oban & SQLite-vec.
- **3-Tier Answering Engine**: Tier 0 (exact match cache), Tier 1 (QA pairs vector search), Tier 2 (hybrid FTS5 + vector search with snippet excerpts & live LLM streaming summary), Tier 3 (unanswered query logging & nightly batch generation).
- **Authentication & Security**: POC guest bypass, Google OAuth, Google Secure LDAP, mTLS client certificate verification gate, Admin sudo-style elevation with auto-expiry — each administrator confirms identity with their own account (LDAP password or a recent sign-in), no shared admin password; a guest-mode warning banner on every screen.
- **Telemetry & Metrics Dashboard**: Token usage, request latency, provider breakdown, rate limiting (429) tracking, and data ingestion token efficiency analytics.
- **Production Operations & Backup Infrastructure**:
  - SQLite online backup (`VACUUM INTO`) across all app databases and platform database with automated retention rotation.
  - WAL checkpointing (`TRUNCATE` mode) integrated into Nightly Batch phase 6.
  - Automated temporary file & OCR cache garbage collection (`AskDrive.Cleanup`).
  - CLI commands (`./app.sh backup`, `./app.sh backup status`, `./app.sh backup checkpoint`).
- **管理画面からのアップデート**（v0.1.30〜）: 全体管理の「アップデート」タブで最新版を確認し、サーバーとバッチを動かしたまま裏でビルドして、短い再起動で切り替える。実行中のバッチは区切りで一時停止し、再起動後に続きから再開。再起動中は全画面に「アップデート中」を表示。毎晩の確認と自動アップデート（夜間枠の開始時のみ）の設定。アップデートの開始・完了（正常に稼働）・失敗を Google Chat に通知
- **LLM プロバイダ & クラウドモデル選択**（v0.1.44〜、v0.2.1）: Ollama / LM Studio / Gemini / Google Agent Platform（旧 Vertex AI。API キー、生成のみ）/ Claude / OpenAI。夜間バッチ・チャット要約・埋め込みを個別に設定。Agent Platform では公式ドキュメント・Model Garden に基づくモデル一覧をプルダウンで選択可能にし（手入力への切り替えも対応）、最適な `gemini-2.5-flash` をデフォルト化。未検証クラウド API（Gemini, Claude, OpenAI）には「(実験的)」を明示。保存済みの API キーは伏せ字で表示
- **チャット要約の回答スタイル**（v0.1.36〜）: 窓口ごとに 簡潔 / 対話調 / 詳しく / やさしく から選ぶ（抜粋だけを根拠にする規則はどれでも同じ）
- **Ollama と外部プログラムの管理を全体管理に集約**（v0.1.45〜0.1.49）: 「インストールとアップデート」タブの「Ollama（ローカル推論）」カードでインストール（`./app.sh install-ollama`）・起動、モデルの一覧・取得・まとめて取得・削除。窓口は取得済みのモデルから選ぶだけで、自動取得はしない
- **HTTPS の運用**: Let's Encrypt の証明書をバリュードメインの DNS API（DNS-01）でアプリ自身が取得・夜間に自動更新（v0.1.37〜）。API ゲートウェイ（さくらのクラウド + Google ログイン）を前段に置く構成に対応（秘密ヘッダー `X-Apigw-Secret`、v0.1.38〜）
- **インデックス対象は文書だけ**（v0.2.4）: Google ドキュメント / スプレッドシート / スライド、PDF、Word・Excel・PowerPoint、テキスト、Markdown、CSV、HTML の許可リスト。バッチ・プログラム・ソースコードなどは対象外。旧形式の .doc / .xls / .ppt は LibreOffice で変換して取り込む
- **メールアドレス補完の高速化**（v0.2.5）: Secure LDAP のユーザー一覧を毎晩取得して全体の DB に保存し、入力中の候補と保存時の存在確認をその一覧で行う（一覧にない人だけディレクトリに問い合わせ）
- **画像付きの手順書の効率スコア**（v0.2.5）: PDF はページあたりの文字数で評価し、スクリーンショットの多い手順書を「要改善」にしない。画像への言及を見分けて、画像内の文字は検索対象外である旨を案内
- **窓口管理者向けの「API利用量・ログ」**（v0.2.6）: 質問数と解決数、質問の処理と夜間バッチのトークン、返答速度（良好／ふつう／やや遅い）。API エラーは直近 7 日間を表示し「確認済み」で非表示に、利用ログは 90 日で削除
- **チャットの「解決した」ボタン**（v0.2.6）: 押すと解決として記録（取り消し可）。「この回答に追加で質問」は前の回答を未解決として扱い、QA で答えた質問でも管理画面の未解決の一覧に載せる
- **ドキュメント一覧の絞り込み**（v0.2.6）: 名前・状態・ファイル形式（拡張子）・トークン効率で絞り込み、効率順などで並べ替え、表示中の平均トークン/KB と評価ごとの件数
- **Drive の認証は Google アカウント認証が基本**（v0.2.7）: 新しい窓口の初期値を Google アカウント認証にし、サービスアカウントは「詳細設定」に（担当者の異動・退職に左右されない運用向け）
- **数の表示と FAQ**（v0.2.7）: 3 桁ごとの区切り、カードの大きな数は「12.3 万」「1.2 億」に短縮。窓口管理者向けのよくある質問 [docs/FAQ.md](docs/FAQ.md)
- **夜間バッチの対象外の指定**（v0.2.8）: 窓口管理者が、同期フォルダ内の旧版・下書き・名簿などのファイルやフォルダを「ドキュメント」タブで対象外に（指定した時点でインデックスから外し、Drive の ID で管理）
- **チャットの複数行入力と待ち受けポートの限定**（v0.2.8）: 質問欄で Shift+Enter で改行。AskDrive は管理画面で設定した HTTP / HTTPS のポートだけで待ち受け、汎用の `PORT` や Erlang の分散用ポートで同じ Mac の別の Web アプリを妨げない
- **利用状況タブ**（v0.2.9）: 窓口の管理画面に、よく使うユーザー（質問回数・トークン・解決率）とよくある質問。全体管理に、ユーザーごとの全窓口の合計（窓口別の内訳つき）。ユーザーごとの記録に質問の文面は持たず、90 日で削除。全体管理の「API利用量・ログ」を全窓口の合計に
- **クラウド API の窓口は夜間バッチの生成を同時に**（v0.2.10）: 同じ API キー（Vertex はプロジェクト）を使う窓口は同時実行数を分け合い、429 で自動的に減らして戻す。窓口の設定に「同時に生成する数」（1〜32、既定 4）。ローカル LLM の窓口と取り込みは従来どおり 1 つずつ
- **規則に当てはめて答える AI 要約と全体管理のタブの並び**（v0.2.11）: 「この名前は命名規則に沿っていますか？」のような質問に、抜粋の規則を当てはめて答える（名前そのものが文書に無くても）。全体管理のタブは「API利用量・ログ」「利用状況」「全体設定」を左に
- **AI 要約に渡す抜粋を増やす**（v0.2.12）: クラウド API なら最大 8 件（ローカル LLM は 4 件）、最も関係の深い文書は見つかった部分の前後も渡す。回答の後に付いた「資料からは確認できませんでした」と、存在しない番号の引用を取り除く
- **考えて答える回答**（v0.2.13）: クラウド API では、規則に沿っているかの確認や、文面の奥に目的がある質問だと判断したとき、関係する文書を丸ごと渡して思考させ、規則の目的に照らした判定・直し方の例・目的に合う別の方法を答える。FAQ にその質問と回答があれば FAQ を基に。一問一答の質問とローカル LLM は従来どおり。README に FAQ 文書の書き方
- **要約の Markdown の表示**（v0.2.14）: 見出し・入れ子の箇条書き・番号付きリスト・太字などを整えて表示（エスケープしてから変換し、リンク・画像・タグは作らない）
- **初期設定で Google Agent Platform を選べる**（v0.2.15）: 回答生成のプロバイダに Agent Platform（API キー、任意のプロジェクト ID とリージョン）。選択肢は Google の API（Gemini、Agent Platform）を先に
- **要約の Markdown の視認性強化と仕様明記**（v0.2.16）: 太字（700）と高コントラスト色（黒/白）で日本語環境でも明瞭に強調、`** aaa **` 等の内側余白に対応。見出し・インラインコードの視認性向上、サポート・非サポート仕様のドキュメント化
- **「もっと詳しく」「やさしく言い直す」と役割ごとの資料**（v0.2.17）: 回答スタイルは窓口の設定を既定に、利用者は AI 要約の下のボタンで同じ抜粋から詳しく・やさしく作り直せる（クラウド API の窓口）。同期するフォルダは URL を貼り付けるとフォルダ ID を取り出して保存。窓口管理者のスタートアップガイド（Step 1〜7）と利用者向けの「チャットの使い方」を追加
- **macOS の常駐サービスを LaunchDaemon に移行**（v0.2.18）: macOS 15 以降の「ローカルネットワーク」制限で同一 LAN の端末から接続できない問題を解消するため、`/Library/LaunchDaemons/com.askdrive.server.plist` に登録（実行はインストールしたユーザーの権限）。`/etc/sudoers.d/askdrive` で開始・停止・再起動だけをパスワードなしで許可し、`deploy.sh` からの再起動や旧 LaunchAgent からの移行に対応
- **「対象外にする」メニューが自動更新で閉じる問題の修正**（v0.2.19）: 管理画面の 5 秒ごとの自動更新でも、文書一覧の「対象外にする」メニューやアプリ切り替えなどの開閉式の欄が閉じず、選ぶか閉じるまで開いたままに
- **チャット画面のスマートフォン・タブレット対応**（v0.2.20）: iPhone / iPad の Safari、Android の Chrome でチャットを使えるように。画面の高さを実際に見えている高さに合わせて質問欄が画面外に押し出されないようにし、タッチ端末では改行キーで改行・ボタンで送信、入力時の自動ズームの防止、ノッチ・ホームバーの余白、狭い画面と横向きでのヘッダー・案内の調整。管理画面は PC 前提のまま遮断せず、スマートフォンでは「PC での利用を想定」と表示
- **スマートフォンのチャットの見やすさの改善**（v0.2.21）: iPhone SE 3 での確認を受けて、質問欄を全幅にして送信ボタンを次の行に、固定するのはヘッダーと質問欄だけにして状況の行（「履歴」「会話をリセット」）と AI の注意書きは会話と一緒にスクロール、回答が届いたら回答の先頭まで自動でスクロール。PC は従来どおり
- **アップデートできる元のバージョンの下限**（v0.2.22）: 間のバージョンを飛ばしたアップデートを原則として認め、飛ばすと壊れるリリースでだけ、リリースに添付する `release.json` に直接アップデートできる元のバージョンの下限を書く。下限より古いバージョンには中継のバージョンと道筋を案内し（管理画面・`./app.sh update`）、夜間の自動アップデートは 1 晩に 1 段ずつ進む。新しいバージョンに必要な Elixir / Erlang がサーバーにないときはアップデートを始めずに知らせる。管理画面からのアップデートは Git 環境でも常にタグを指定する。v0.2.22 自体はどのバージョンからでも直接アップデートできる
- **RC 版と安定版の切り替え**（v0.2.23）: 新しいバージョンをまず RC 版（`vX.Y.Z-rc.N`）として出し、開発環境で試せるように。全体管理の「インストールとアップデート」に設定「RC 版のアップデートを受け取る」（既定オフ）を置き、オンのときだけ RC 版に手動で上げられる（夜間の自動アップデートは安定版から RC 版へは上げない）。RC 版にする直前に全部の DB をコピーし、「安定版に戻す」でその時点に戻せる。RC 版からより新しい安定版へは手動でも夜間でも進み、起動時に DB が安定版と合うかを確かめ、合わなければ RC 前のコピーに戻す。戻したあとは、RC 版の間の証明書の失効・利用者の無効化・管理者の権限の取り消しをかけ直し、やり直しが必要な変更を一覧に出す。すべてのアップデートの前に DB のバックアップを取る
- **RC 版の画面の整理と、戻したあとの設定**（v0.2.24）: 「RC 版」の欄を「AskDrive のアップデート」のカードの下部に統合。「安定版に戻す」のあとは「RC 版のアップデートを受け取る」を自動でオフにする。初めての RC 版 `v0.2.24-rc.1` で、RC 版へのアップデートと「安定版に戻す」をテストサーバーで確認
- **アップデートのカードを詰める**（v0.2.25）: 「RC 版」の見出しと説明をなくし、説明は「RC 版のアップデートを受け取る」のスイッチの説明文に。最新版で稼働しているときの「今すぐアップデート」の横の一文をなくし、ボタンの右に「バッチの実行中にビルドが終わったら…」を並べて縦の幅を減らした。RC 版 `v0.2.25-rc.1` から安定版への切り替えもテストサーバーで確認する
- **RC 版から安定版へ進むときの DB の確認の修正**（v0.2.26）: 起動時の確認（F-1515）で表を `CREATE TABLE` の文面ではなく中身（名前順の列・外部キー・UNIQUE 制約）で比べるように。古くから使っている DB は列の並び順が新しい DB と違うため、v0.2.25 では RC 版から安定版へ上げると「一致しない」と判定して RC 前のコピーに差し替えていた
- **すべてのアップデートで前のバージョンに戻せるように**（v0.2.27）: 安定版からのアップデートの直前に全体と全窓口の DB のコピーを 1 つだけ取り（次のアップデートで置き換え）、安定版になってから 7 日間は管理画面の「vX.Y.Z に戻す」で前のバージョンに戻せる。7 日たつとコピーは自動で削除し、戻す前の DB の退避も 7 日で削除。戻したバージョンには夜間の自動アップデートで上げ直さない。戻したあとの「やり直しが必要な変更」の設定は値で比べる（アップデートの記録だけで出ていた誤表示を修正）。リリースは手元の PC から `scripts/release.sh` で出す（GitHub Actions の macOS の空き待ちをなくし、タグから公開まで数秒に）。v0.2.26 以前からのアップデートではコピーを取らないため、戻せるのは v0.2.27 からの次のアップデートから
- **管理画面の保存と有効化の分離**（v0.1.39〜）: 「保存」は値の保存だけ、機能ごとの有効・無効はスイッチですぐに反映

---

## Future Enhancements & Roadmap Candidates (0.2.0+)

### 1. UI / UX & Internationalization (i18n)
- **Dark Mode / Theme Customization**:
  - Seamless system/light/dark theme switching and customizable branding per desk (custom logo and color accent).

### 2. Connector & Data Source Expansions
- **Additional Enterprise Knowledge Sources**:
  - Ingestion connectors for Notion, Slack channels, Confluence spaces, and local filesystem folders alongside Google Drive.
- **User Feedback Loops**:
  - Direct 👍 / 👎 answer rating in chat UI, automatically feeding low-rated answers to administrators for Tier 1 FAQ curation.

### 3. Advanced Networking & Architecture
- **アップデート通知の Slack・Microsoft Teams 対応**:
  - 現在は Google Chat の Webhook に対応。Google Drive を使う組織でもチャットは Slack や Teams という場合を想定し、通知先を選べるようにする（いずれも Incoming Webhook に JSON を POST する方式）。
- **コードだけの更新の再起動なし適用（ホットパッチ）**:
  - マイグレーション・依存関係・プロセス構成の変更がない更新に限り、変更されたモジュールを稼働中のサーバーに読み込み、営業時間中でも利用者を中断せずに更新する。安全に適用できない場合は現在の再起動方式に切り替える。
- **DNS & Network Telemetry**:
  - DNS request logging and intranet latency analysis for air-gapped or restricted enterprise networks.
- **AI ノードによる負荷分散（ローカル AI のままクラスタ化）**:
  - **目的**: プライバシーを重視してローカル AI（Ollama）を使う場合、要約は 1 台あたり毎分 2〜5 件が限界になる。文書と質問を社外に出さないまま、台数を増やして処理能力を上げる（クラウド API を使う構成は 1 台で数百人規模まで足りるため対象外）。
  - **構成**: すべての機能が動く**プライマリノード**（1 台。Web 画面・SQLite・Oban・検索・夜間バッチの管理）を中心に、Ollama による AI 処理（埋め込み・チャット要約・QA 生成）だけを担当する **AI ノード**を追加できるようにする。AI ノードは同じ AskDrive を「AI ノード」として起動し、データベースは持たない。データベースはプライマリの 1 台のままなので、SQLite と Oban の SQLite 版（`Oban.Engines.Lite`）をそのまま使える（AskDrive 全体を複数台にすると PostgreSQL・pgvector への移行が必要になり、負荷もほとんど減らないため採らない）。
  - **Elixir の機能の活用**:
    - Erlang の分散機能でプライマリと AI ノードを 1 つのクラスタにする（組み込み済みの `DNSCluster`、または IP の固定リスト）。
    - AI ノードは Erlang のプロセスグループ（`:pg`）に担える役割を登録し、プライマリは空いているノードに振り分ける。ノードが止まれば自動で一覧から外れ、処理中の要約は別のノードでやり直すか抜粋だけで回答を続ける（F-419）。
    - AI ノードで生成した要約の文字を、利用者の画面のプロセス（LiveView）へ直接メッセージで送る。ストリーミング用の仕組みを新たに作らずに逐次表示でき、停止ボタン（F-429）は AI ノード側のプロセスを終わらせるだけで済む。
    - 1 台で 1 件ずつの `AskDrive.LLM.Semaphore` を AI ノードごとの空き管理に広げ、N 台で N 件を同時に処理する。夜間バッチの QA 生成はチャンク単位で全ノードに配って並べる。
    - Ollama のインストールとモデルの取得（F-837 / F-838）を、プライマリの管理画面から各 AI ノードで実行する。
  - **役割分担**: Ollama は 1 台でモデルを 1 つずつ読み込むため（`OLLAMA_MAX_LOADED_MODELS=1`）、昼間は役割を固定する（例: AI ノード 1 は質問の埋め込み専用、2〜N は要約専用）。夜間は全ノードで取り込みの埋め込みと QA 生成を分担する。
  - **処理能力の目安**: AI ノード 4 台で要約は毎分 8〜20 件。Tier 0 / 1 で答えられる質問は要約を使わないため、数百人規模の社内利用が見込める。
  - **セキュリティ**: Erlang の分散機能は参加した機械どうしで任意の処理を実行できるため、ノードは外部から届かない社内ネットワークに置き、ノード間の通信を TLS で暗号化し、参加用の cookie は推測できない値をプライマリの管理画面で管理する。
  - **段階的な進め方**: (1) Ollama の接続先を複数登録し、プライマリが空いている接続先へ HTTP で振り分ける（Erlang の分散機能を使わない小さな改修。台数に比例して速くなるかを確かめる）→ (2) 上記の AI ノード構成（逐次表示・停止・故障時の切り替え・画面からの管理）→ (3) プライマリ自体の複数台化（PostgreSQL への移行が必要。数千人を超えて Web 画面かデータベースが限界になったときだけ検討）。
- **手動スタンバイ切り替え・フェイルオーバー支援（OSメンテナンス対応）**:
  - ホスト OS の脆弱性パッチ適用やカーネル更新・再起動時に、サービス停止を最小限（WebSocket の一瞬の再接続のみ）に抑えてセカンダリサーバーへ切り替える手動マイグレーション（Active-Standby）運用支援。
  - SQLite オンラインバックアップ（`VACUUM INTO`）を活用した安全な DB 同期、セカンダリ側での夜間バッチ誤稼働防止（スタンバイ待機モード）、ロードバランサー/DNS 切替後の整合性チェックおよび切り戻し手順の体系化・CLI 支援コマンド。
