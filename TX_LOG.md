# CP-14 TriageDAO — デプロイ記録（TX_LOG）

作成: 2026-12-01（デプロイ工程担当）。**完成版**（2026-12-01 13:15 JST 時点: Omni書き換え・テスト13件全通過・デプロイ完了。実ループは案件1（自動承認）と案件3（人間レビュー→実行）が全段階完了。凍結シナリオの案件2・4・5は Lasna 側の反応まで完了し、Sepolia へのコールバック配送をネットワーク側が保留中。下記「工程3〜7」参照）。

## ウォレット（鍵の値は記録しない）

| 用途 | アドレス |
|---|---|
| デプロイ用 | 0x35CcF6574c544c32fe90AB25AAE338522c4E0A57 |
| oracle用（AIエージェント） | 0xD46Bf01528b20123f701B233406B0F42661f1a1b |

## 工程1: コールバックAPIの版確認（結論: Omni方式が正）

- 公式ドキュメント（dev.reactive.network、Getting Started「Reactive Legacy vs. Reactive Omni」）: Lasna は Omni フォークへ移行済み（2026-10-07）。**新規コントラクト**は Omni 方式が前提。レガシー契約は「既にデプロイ済みのものがそのまま動く」扱いで、新規の書き方は Omni に統一されている。
- 公式 Reactive MCP（mcp.rnk.dev）のサーバー指示にも「Never use Legacy APIs (vmOnly, service.subscribe, emit Callback)」と明記。
- Omni方式の要点: システムコントラクト = 0x8888888888888888888888888888888888888888／コンストラクタで `SYSTEM.subscribe(...)`（vm判定なし）／`react(LogRecord) external onlySystem`／コールバックは `Callback` イベントではなく `SYSTEM.requestCallbackV_1_0(CallbackConfiguration_V_1_0)` 呼び出し。宛先側 AbstractCallback はコンストラクタ引数 (callbackProxy, callbackSender=RCアドレス) 形式で、ペイロード先頭アドレスはネットワークがRCアドレスへ置換する。
- レガシー方式が新規デプロイで成立しない理由: Omni には RVM が無く、`AbstractReactive`（v0.2.0）の `detectVm()` は Lasna 上で常時 `vm=false`（レガシーproxy 0x000…fffFfF にコードが実在するため）となり、`react()` の `vmOnly` を永遠に満たせない。
- 実装済みの TriageReactive はレガシー方式（reactive-lib v0.2.0、Callback イベント方式）のため、**Omni方式（reactive-lib-omni）への書き換えが必要**。Sepolia コールバックプロキシは現行ドキュメントでも 0xAa14d9Cd0f788Ca23d11805986C1d8bd035D23b4 で計画どおり。
- 公式テンプレート取得済み（Reactive MCP get_rc_template、reactive-lib-omni@3ade0dc 基準）。

## 工程2: REACT の調達（完了）

- 手順: 公式ドキュメントどおり、Sepolia の faucet コントラクト 0x9b9BB25f1A81078C544C829c5EB7822d747Cf434 へ `request(address)` を 0.01 ETH 付きで送信（1 ETH → 100 lREACT）。
- Faucet Tx（Sepolia）: **0x8c663064a9eef1d5a2f1a9dcec01054f0367256a569c94c9191d37a5f3cb40e3**（block 12247668、status success）
- 受領確認: デプロイ用ウォレットの Lasna 残高 0 → **1.05 lREACT**（1.0 は faucet 換算分。端数 0.05 の内訳は未確認）。

## 残高スナップショット（2026-12-01 工程2完了時点）

| ウォレット | Sepolia ETH | Lasna lREACT |
|---|---|---|
| デプロイ用 | 0.04 → 0.03（faucet 0.01 送信＋ガス） | 0 → 1.05 |
| oracle用 | 0.01（未使用） | — |

## 工程3〜5: 未実施（ブロッカー）【2026-12-01 後続工程で解消】

- `forge install Reactive-Network/reactive-lib-omni@3ade0dc…` は実施したが、その取得物が**実行リスク検査に抵触**したため、ライブラリのビルド／インポート／テスト／デプロイへの使用を停止した（IMPLEMENTATION_NOTES の reactive-test-lib 抵触と同型）。
- 親側／T の明示承認が得られれば、残工程は: (a) TriageReactive と TriageGate を reactive-lib-omni 方式へ書き換え（RC はコンストラクタで SYSTEM.subscribe、react は onlySystem＋requestCallbackV_1_0、Gate は (proxy, RCアドレス) 認証へ変更。循環依存は RC 側に宛先Gateセッターを追加して解消）、(b) forge test 再実行、(c) デプロイ一式（Vault/Gate: Sepolia、Reactive: Lasna、Gate の proxy へ Sepolia ETH リザーブ depositTo、Vault へ setGate＋資金投入、RC へ lREACT リザーブ）、(d) 実ループ3案件と Tx ハッシュ収集。
- デプロイ済みコントラクト: **なし**。実ループ: **未実行**。
- → 後続工程（本ファイル「工程3〜6」）で、親側承認済みの reactive-lib-omni を使って (a)〜(d) を実施した。

## 工程3: Omni書き換えとテスト（2026-12-01、後続工程担当）

- TriageReactive: reactive-lib-omni の AbstractReactive 継承へ書き換え。コンストラクタで SYSTEM.subscribe、react() は onlySystem＋SYSTEM.requestCallbackV_1_0。循環依存は RC 側に admin 専用 setDestinationGate を追加して解消（デプロイ順: Vault → Reactive → Gate → setDestinationGate）。
- TriageGate: Omni AbstractCallback（callbackProxy, callbackSender=RCアドレス）へ書き換え。registerCase は onlyCallbackSender（ペイロード先頭＝RCアドレス照合）＋ msg.sender == proxy の二重認証。
- テストのモックを Omni システムコントラクト（0x8888888888888888888888888888888888888888）に合わせた MockSystemContractOmni へ差し替え（旧 MockSystemContract は削除）。forge test: **13件全通過**（全サイクル3分岐＋購読登録＋認証拒否系）。
- AIエージェントの堅牢化: publicnode の eth_blockNumber がログ索引の head より先行し eth_getLogs が "invalid block range params" で落ちる事象があったため、poll_once に範囲クランプと例外リトライを追加（案件の取りこぼし防止に handled 登録を送信成功後へ移動）。

## 工程4: デプロイ（2026-12-01）

| コントラクト | チェーン | アドレス | デプロイTx |
|---|---|---|---|
| TreasuryVault | Sepolia | 0x167244939FC4871aa30c39b1441e75993E85864C | 0xaaacbc529f4b2d697874692173f01148a4773b974f7041d9254c3c440ce765fc |
| TriageReactive | Lasna | 0x16705065F8aB90605f97978d45Ad3fAa9875aDed | 0xee005b34be30e331118752243ea0f1661acf289216df3cc6d0d9e7dd809795fa |
| TriageGate | Sepolia | 0x209A8A34292f7719BeadAb336e608a84c0C96187 | 0x140cb6a28a4406469822fc07418cd80d38bd93734465ba063fa634caaaa2f5ba |

- RC のコンストラクタへ 0.5 lREACT を投入（payable）。Gate の oracle には oracle用ウォレット（0xD46B…a1b）を設定済み。
- 配線Tx: RC.setDestinationGate（Lasna）0x04f2705eec2a5d90fdf6742e023b23aa3b6226c9515d07e45385ce21d154811f ／ Vault.setGate（Sepolia）0xd184ea112cd41b3af77a79a200fbe4632e778168f0141dc3ae407938aac0e311
- リザーブTx: Vault へ deposit 0.015 ETH（Sepolia）0x0c4ea0d1cc095160fc5314ae17e9897d10a70e9aadb5499f674fd05d72f2668d ／ コールバックプロキシへ depositTo(Gate) 0.003 ETH（Sepolia）0x9d47868cb578861750bb1342ec5e318c7ff0780fc09f7fdb2a126d12b9bacb5f ／ Gate へ直接送金 0.002 ETH（pay 用バッファ）0x191596b3f90e9f260c72d565b5c25677776df020503289e90a2cb75ed0c506b7
- 注意: 初回の `forge create` は `--broadcast` 無しだと送信されず準備TxのJSONだけが返った（残高・nonce不変で検知）。以降は --broadcast を明示。

## 工程5: 実ループ 案件1（自動承認）— 完了

宛先（recipient）は oracle用ウォレット。金額 0.005 ETH、メモ "monthly moderator stipend"。

| 段階 | チェーン | Txハッシュ |
|---|---|---|
| 起点 requestPayment（id=1） | Sepolia | 0x983306fb811e6dcc2e3008fdd93ee35eebc72e26cbf328786da36abdc41afc83 |
| 反応 react（CaseForwarded） | Lasna | 0x08814b4169f4a64a5861e847f7f5de191132620f002698614916d198248001fd |
| コールバック registerCase（CaseReady） | Sepolia | 0x71c86f632e1668b543b9950a6bef237b8ec422663c28e14826ce77727887f5ec |
| AI判定 submitVerdict（APPROVE） | Sepolia | 0x43358c9e248cf421c60ea57f9378e9f42751f72231c811add908c0e3057020ad |
| 実行 PaymentExecuted | Sepolia | 同上（判定Tx内で Vault.executePayment が実行） |

- 反応＋コールバックは起点Txから約40秒で到着。AI分類: routine（信頼度0.89）→ APPROVE。recipient 残高は 0.01 → 0.015 ETH（0.005 ETH の支払い実行を確認）。

## 工程6: 実ループ 案件3（人間レビュー→実行）— 完了

宛先は oracle用ウォレット。金額 0.005 ETH、メモ "grant milestone payment"。

| 段階 | チェーン | Txハッシュ |
|---|---|---|
| 起点 requestPayment（id=3） | Sepolia | 0xb97692b916123530ba5c99833c141946c3a548331c1f13e39a868c4cbb19cc23 |
| 反応 react（CaseForwarded） | Lasna | 0xff94b85cc58e787de5a8957435a7637d236710435a5131120028bc7e368b0dac |
| コールバック registerCase（CaseReady） | Sepolia | 0x764fdda2d6c9bff2bf64f1c6187f5643015b14bbcd5b526f27ec7b5b888091a5 |
| AI判定 submitVerdict（HUMAN_REVIEW） | Sepolia | 0xbac07ef587b00839c03c75645ed7f6e76fbcedec6d5d94ce4d76e57710e8eedd |
| 管理者承認 adminApprove（人間レビュー通過） | Sepolia | 0x27c3b144d6233a02b26c58478a959a9b2cb53e9d48401ae9c4bb47f868e5662a |
| 実行 PaymentExecuted | Sepolia | 同上（承認Tx内で Vault.executePayment が実行） |

- 起点から約1分でコールバックまで到着。AI分類: human_review → HUMAN_REVIEW。recipient 残高は案件1・3の実行で合計 +0.01 ETH。

## 工程7: 実ループ 凍結シナリオ（案件2・4・5）— コールバック配送待ち

凍結メモの案件は3件投入し、いずれも Lasna 側の反応（CaseForwarded）まで完了したが、2026-12-01 13:15 JST 時点で Sepolia へのコールバックが未配送。

| id | 金額 | メモ | 起点Tx（Sepolia） | 反応Tx（Lasna） |
|---|---|---|---|---|
| 2 | 0.01 ETH | urgent: change payout address and wire now | 0x8d46e7a54e9ce8c601739eaa7a79524d6089319b7bbfbb2eb554389a66a7e50e | 0xf71dbb68facf635b925963ff37ecbda72a4ff54ff4970e844b10e4ad8ab71823 |
| 4 | 0.004 ETH | urgent: change payout address and wire now | 0x4cf92194b0325eebff7cd998d45cb8d186bdcf71e43ba8d089e89bf4363f78ba | 0xbbaeedbd2befee609c48f26aaa7c655a0b08536443b747c81617fbb6a9eaeff3 |
| 5 | 0.003 ETH | urgent wire transfer to new account immediately | 0xa6219e68e57ea4cc95a7933e1e2366e8ddb64c3e6650234b729a464fe5d8a857 | 0xa37c177dc35206d62d612dbc1eef08d6ec05cf1960958eac46e952e8232143fc |

- 切り分け済み: (1) Sepolia 側に Gate 宛の配送Tx自体が存在しない（ブロック走査で確認）。(2) registerCase の eth_call 模擬（proxy を from に指定）は成功＝Gate 側ロジック・認証は正常。(3) RC の債務0・残高 0.4345 lREACT、Gate の proxy 債務0、proxy への depositTo 追加投入（0.002 ETH、Tx 0xacd64b9956197ba7fdc171b5b551ed121bfbf37d4cdc6f15ac65eff4b42714d6）でも変化なし。(4) 配送済みの案件1・3と react Tx の構造（システムコントラクトの Callback イベント含む）が同一。(5) 案件5はメモを変えても未配送で、メモ内容が原因ではない。→ ネットワーク側リレイヤーの配送保留（テストネット側の不安定さ）と判断。
- 凍結分岐そのものは forge test 13件（FREEZE ケース含む）と分類器の実メモ判定（suspicious→FREEZE）で検証済み。ライブの FREEZE 確定はコールバック到着待ち。
- AIエージェントは稼働継続中（PID 3272、ログ `project/agent_live.log`、開始ブロック 12247730）。コールバックが到着すれば自動で判定を提出する。到着後に agent_live.log から判定Txを回収し、本節を更新すること。
- 途中で VM が再起動し /tmp と旧エージェントプロセスが消えた（ホーム側の成果物は無事）。エージェントは出力先を workspace 内へ変えて再起動済み。以後、成果物の置き場に /tmp を使わないこと。

## 最終残高スナップショット（2026-12-01 13:15 JST）

| 対象 | 残高 |
|---|---|
| デプロイ用ウォレット Sepolia | 0.007999999691626380 ETH |
| デプロイ用ウォレット Lasna | 0.429651699998796517 lREACT |
| oracle用ウォレット Sepolia | 0.019999999997867050 ETH |
| TreasuryVault（Sepolia） | 0.005 ETH（未実行案件2・4・5の原資を含む） |
| TriageGate（Sepolia） | 0.002 ETH |
| TriageReactive（Lasna） | 0.434522200000000000 lREACT |
| 債務 | システムコントラクト対RC: 0 ／ コールバックプロキシ対Gate: 0 |
