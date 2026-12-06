# TriageDAO 実装メモ（2026-12-01、実装工程担当）

対象計画: `../PLAN.md`（CP-14 Reactive Omni Buildathon、提出締切 2026-12-05 20:00 UTC）
このメモの範囲: ローカルの実装とテストまで。デプロイ・テストネット送信は行っていない。

## 実装したもの

### コントラクト（src/、Foundry / solc 0.8.39、forge build 成功）

| ファイル | 内容 |
|---|---|
| `src/TreasuryVault.sol` | 起点（Sepolia想定）。`requestPayment(recipient, amount, memo)` が連番IDを採番し `PaymentRequested(id, recipient, amount, memo)` を発行。資金保管（receive/deposit）。実行は `setGate` で一度だけ設定する TriageGate 経由のみ（`executePayment` / `freezePayment` は gate 専用）。人間レビュー用の `adminExecute`（凍結済みは実行不可）も実装 |
| `src/TriageReactive.sol` | Reactive（Lasna想定）。`AbstractReactive` 継承。コンストラクタで Sepolia(11155111) の TreasuryVault の `PaymentRequested` を購読（ネットワーク側インスタンスのみ）。`react()` は topic から id・recipient、data から amount・memo を復号し、宛先 TriageGate への `Callback` イベント（宛先チェーン Sepolia、gasLimit 1,000,000＝最小要件100,000超）で `registerCase(address,uint256,address,uint256,string)` ペイロード（先頭はプロキシ置換用のアドレスプレースホルダ）を要求 |
| `src/TriageGate.sol` | 宛先（Sepolia想定）。`AbstractCallback` 継承し、コンストラクタ引数のコールバックプロキシ（計画値 0xAa14d9Cd0f788Ca23d11805986C1d8bd035D23b4）だけが `registerCase` を呼べる認証＋RVM ID チェック。案件を `AWAITING_AI` で登録し `CaseReady` を発行。AI受け口 `submitVerdict(id, verdict)`（oracle EOA専用）: APPROVE→Vault実行＋`CaseExecuted`／FREEZE→Vault凍結＋`CaseFrozenAlert`／HUMAN_REVIEW→`HumanReviewRequested`。人間レビュー後の `adminApprove` / `adminFreeze` も実装 |

### Foundry 単体テスト（test/、forge test: 10件全通過）

- `test/TriageDAO.t.sol`: 起点→反応→コールバック→判定→実行の全サイクルをローカル模擬し、計画のデモ3分岐（自動承認で送金実行／凍結で資金が動かず admin でも実行不可／人間レビュー後に admin 承認で実行）を検証。加えて購読登録（モック経由）・イベント発行・認証拒否（非プロキシのコールバック、非oracleの判定、二重登録、Vault直接実行、異なる起点からの react）を検証
- `test/MockSystemContract.sol`: システムコントラクト（0x0000…fffFfF）のモック。テスト内でそのアドレスへ etch し、ネットワーク側インスタンスの VM 判定と購読呼び出しを再現する

### AIエージェント（agent/、Python 3.12、venv 内に web3 8.0.0 / scikit-learn 1.9.1）

| ファイル | 内容 |
|---|---|
| `agent/data/training_data.csv` | 学習データ90件（routine 30／suspicious 30／human_review 30、メモ文＋金額＋ラベル） |
| `agent/classifier.py` | TF-IDF（1–2gram）＋ロジスティック回帰。起動時にリポジトリ内データで学習（外部APIなし） |
| `agent/policy.py` | 計画どおりのポリシー: suspicious（信頼度0.5以上）→ FREEZE／routine かつ信頼度0.8以上 かつ 0.1 ETH以下 → APPROVE／その他 → HUMAN_REVIEW |
| `agent/agent.py` | 本体。`CaseReady` をポーリング検知→分類→ポリシー判定→`submitVerdict` 送信の骨組み。鍵は環境変数 `TRIAGE_AGENT_PRIVATE_KEY` からのみ読み、無い場合はドライラン（送信せず判定ログのみ）。`--simulate` でオフラインのデモ3案件を実行可能 |
| `agent/test_agent.py` | 分類器・ポリシーのオフラインテスト 5件全通過（ホールドアウト精度0.85以上も検証）。`--simulate` の実出力でも3案件が APPROVE／FREEZE／HUMAN_REVIEW に計画どおり分岐することを確認済み |

## 検証済み（実測）

- `forge build` 成功（警告は forge lint の reentrancy-events 指摘のみ。全経路で状態更新を外部呼び出し前に行っているため実害は限定的だが、デプロイ前にイベント発行順の見直し余地あり）
- `forge test`: **10件全通過**（全サイクル3分岐＋認証・購読まわり）
- `agent.py --simulate`: 3案件が計画のデモシナリオどおりに分岐
- `test_agent.py`: **5件全通過**

## 未検証・注意点

1. **reactive-test-lib は未使用**。`forge install Reactive-Network/reactive-test-lib` で取得を試みたが、取得物が実行リスク検査に抵触したため、使用（インポート／ビルド／実行）を中止した。全サイクル模擬は上記モック＋手動の LogRecord 投入とコールバック配送で代替した。`lib/reactive-test-lib/` は未使用のまま残置し、`forge install` により `.gitmodules` と `foundry.lock` が変更されている。使用可否は親側の判断待ち。
2. **コールバック要求 API の版差異**。計画書は Omni の `requestCallbackV_1_0` に言及するが、雛形に固定された reactive-lib v0.2.0（foundry.lock）の方式は `Callback` イベント発行による要求で、本実装はそちらに合わせた。現在の Lasna（Omni）でどちらの方式が正かは、デプロイ工程の前に公式ドキュメント／実機で要再確認。方式が異なれば `TriageReactive.react()` の末尾の変更で済む設計にしてある。
3. **実チェーン未検証**。購読の実発火、コールバックの実配送、プロキシ認証、リザーブ（lREACT／Sepolia ETH）と債務の挙動はテストネットでしか確認できない。エージェントのライブモード（RPC接続・イベント取得・Tx送信）もデプロイ後に初検証となる。
4. エージェントの oracle 用鍵は未用意（デプロイ時に TriageGate のコンストラクタへ渡す oracle アドレスと対になる EOA が別途必要）。ドライランでの動作確認は済み。
5. 分類器の学習データは自作の90件。実運用の文面分布とは異なるため、精度はデモ用途の水準。

## 残る作業（デプロイ以降、別工程）

- **デプロイ用ウォレットは用意済み**（アドレス: 0x35CcF6574c544c32fe90AB25AAE338522c4E0A57）。本工程では鍵の使用・デプロイは行っていない。
- Sepolia ETH の調達（faucet）→ REACT への変換、TreasuryVault／TriageGate の Sepolia デプロイ、TriageReactive の Lasna デプロイ（payable で lREACT 初期投入）、Gate のリザーブ投入、Vault への `setGate` 実行。
- 実ループで案件1〜3を実行し、Txハッシュ5段階（起点／Reactive／コールバック／AI判定／実行）を収集して TX_LOG 化。
- コントラクト検証（Reactscan／Sepolia Etherscan）、README 整備、デモ動画（3分未満）、DoraHacks 提出（目標 12/05 20:00 JST）。

## 追記（2026-12-01、デプロイ工程）: Omni 移行とライブ実証

- TriageReactive／TriageGate を reactive-lib-omni 方式へ移行（詳細は TX_LOG 工程3）。forge test は 13 件全通過（モックは MockSystemContractOmni、旧 MockSystemContract は削除）。
- デプロイ完了（アドレス・Tx は TX_LOG 工程4）。実ループ: 案件1（自動承認）と案件3（人間レビュー→管理者承認→実行）は起点→反応→コールバック→AI判定→実行の全段階をライブで確認。凍結シナリオ（案件2・4・5）は反応まで完了しコールバック配送待ち（ネットワーク側保留、切り分け内容は TX_LOG 工程7）。
- agent.py の堅牢化: publicnode の eth_blockNumber がログ索引 head より先行して eth_getLogs が落ちる事象への対策（範囲クランプ＋リトライ、handled 登録を送信成功後へ）。
- 運用注意: `forge create` は `--broadcast` 必須。`--json` は `--constructor-args` より前に置く（可変長引数が後続フラグを飲み込むため）。
