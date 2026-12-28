<p align="center">
  <img src="images/ijairjack-logo-v2/lockup/ijairjack-lockup-1024.png" alt="IJAirJack — FlashAir Web Terminal &amp; MicJack" width="520" />
</p>

# IJAirJack — FlashAir Web Terminal & MicJack-FA for IchigoJam

📖 **ドキュメント**: **README** | [ブラウザ画面・ボタン・設定ガイド (GUIDE.md)](GUIDE.md)

**IJAirJack** は、東芝 **FlashAir（W-03 / W-04）** 単体を使って、モニターやキーボードを繋がずにパソコンやスマホのブラウザから **IchigoJam 実機** を無線で操作・プログラミングできる Web ターミナル（`IJAirTerm`）に、**[MicJack](https://github.com/micutil/MicJack) 互換コマンド（SD 保存・HTTP 通信・時刻取得）** を統合したシステムです。

---

## 特長
- **IJAirTerm（無線 Web ターミナル）全機能搭載**:
  - 疑似スクリーンエディタ（`Edit:ON` / `Direct`）、折り返し行編集、カタカナ・キャラ/絵文字キーパッド、`Poll` スライダー、`⚙ 設定` 画面（`setup.html`）
- **MicJack 互換コマンド（`?"MJ ..."`）内蔵**:
  - **SD プログラム管理**: `?"MJ SAVE game.bas"` / `?"MJ LOAD game.bas"` / `?"MJ FILES"` / `?"MJ DELETE game.bas"`
  - **SD データ読み書き**: `?"MJ SDWRITE log.csv 123"` / `?"MJ SDREAD log.csv"`
  - **HTTP 通信**: `?"MJ GET http://..."` / `?"MJ POST http://... body"` / `?"MJ GETHOME"` / `?"MJ GETLAST"` / `?"MJ PCT"`
  - **時刻・状態取得**: `?"MJ TIME"` / `?"MJ APS"` / `?"MJ LIP"` / `?"MJ MAC"` / `?"MJ SSID"` / `?"MJ VER"` / `?"MJ MJVER"`

---

## 画面イメージ（操作例）

<p align="center">
  <img src="images/preview.png" alt="IJAirJack 画面イメージ（MJ FILES / MJ LOAD / LIST）" width="520" />
</p>

---

## MicJack 互換コマンド一覧（`bridge.lua` 内蔵）

| コマンド | 動作 |
|---|---|
| `?"MJ FILES"` / `?"MJ DIR"` | FlashAir `/bas/` 内のファイル一覧を表示 |
| `?"MJ SAVE name.bas"` | IchigoJam のプログラムを `/bas/name.bas` に保存 |
| `?"MJ LOAD name.bas"` | `/bas/name.bas` を `NEW` 後に読み込む |
| `?"MJ DELETE name.bas"` | `/bas/name.bas` を削除 |
| `?"MJ SDWRITE file.txt text"` | `/bas/file.txt` へ 1 行追記（センサーログ等に便利） |
| `?"MJ SDREAD file.txt"` | `/bas/file.txt` の内容を 1 行ずつ表示 |
| `?"MJ GET http://..."` | `fa.request` で HTTP GET を実行し応答を送信 |
| `?"MJ GETS https://..."` | `MJ PROXY` 経由で HTTPS GET を実行 |
| `?"MJ GKP 2265"` | `MJ PROXY` 経由で `kidspod.club` からプログラムを取得 |
| `?"MJ PROXY IP:8080"` | HTTPS 中継プロキシを設定（`/ijairterm/proxy.txt` に保存） |
| `?"MJ POST http://... body"` | `fa.request` で HTTP POST を実行 |
| `?"MJ GETHOME url"` / `?"MJ GETHOME"` | デフォルト URL の登録・取得 |
| `?"MJ TIME"` / `?"MJ GETRTC"` | 現在時刻を取得して表示（`APPMODE=5` 等でネット接続時） |
| `?"MJ APS"` / `?"MJ LIP"` / `?"MJ MAC"` / `?"MJ SSID"` | 接続モード・ホスト名・MAC アドレス・SSID を表示 |
| `?"MJ VER"` / `?"MJ MJVER"` | `IJAirJack` バージョン情報を表示 |

> ⚠️ **注意**:
> - FlashAir W-04 の `fa.request` は **HTTP** のみ対応しており、モダンな HTTPS（TLS 1.2/1.3）サイトへの直接接続には対応していません。
> - `?"MJ SDSAVE"` / `?"MJ SDLOAD"` と `?"MJ SAVE"` / `?"MJ LOAD"` は同じ動作（エイリアス）です（`?"MJ DIR"` / `?"MJ FILES"`、`?"MJ DELETE"` / `?"MJ SDDELETE"` も同様です）。

---

## `MJ PROXY`（HTTPS 中継プロキシ）のアイデアと使い方

FlashAir 単体ではモダンな HTTPS（TLS 1.2/1.3）サイトへ直接接続できないため、**同じ Wi-Fi 上のパソコン（Mac / Windows / Linux）を軽量な HTTPS→HTTP 中継役にする** 仕組みを用意しています（`proxy/ijairjack_proxy.py`）。

### 特長（自動登録で手間いらず）
- **IP 自動検出＆自動登録**：`ijairjack_proxy.py` を起動すると、パソコンのローカル IP を自動取得し、FlashAir 内の `/ijairterm/proxy.txt` へ自動で登録します。
- **コマンドの自動利用**：IchigoJam 側で毎回 `?"MJ PROXY <IP>:8080"` を打つ必要はなく、そのまま `?"MJ GKP 2265"` や `?"MJ GETS https://..."` を実行できます。
- **受動動作で軽快**：プロキシは IchigoJam からリクエストが来たときだけ動くため、普段の操作を重くすることはありません。

### 起動方法（パソコン側）
```bash
python3 proxy/ijairjack_proxy.py
```
- 起動後、IchigoJam から `?"MJ GKP 2265"` や `?"MJ GETS example.com"` を実行できます（※FlashAir を `APPMODE=5` 等で同じ Wi-Fi ルーターに繋いでいる場合）。
- 手動でプロキシを指定したい場合は `?"MJ PROXY <パソコンのIP>:8080"` を実行してください。

---

## ハードウェア配線（`Airio RP` / SD 変換基板）

<p align="center">
  <img src="images/connect.png" alt="IchigoJam T と Airio RP (FlashAir W-04) の接続例" width="360" />
</p>

- `Airio RP` **`CMD`** ━━━ IchigoJam **`TXD`**
- `Airio RP` **`DAT0`** ━━━ IchigoJam **`RXD`**
- `Airio RP` **`GND`** ━━━ IchigoJam **`GND`**

---

## 使い方
1. `sd_card/` の中身を FlashAir のルートディレクトリにコピーします（既存の `VERSION=` と `CID=` は維持してください）。
2. **先に IchigoJam の電源を ON** にしてから、**FlashAir（SD スロット側 / Airio RP 等）の電源を ON（またはリセット）** にします。
3. Wi-Fi **`IJAirJack`**（パス `12345678`、または `APPMODE=5` で自宅ルーター）に繋ぎ、ブラウザで `http://ijairjack/`（または `http://ijairjack.local/`）を開きます。

> 💡 **大きなプログラム（20行以上）を `LIST` するときのコツ**：  
> RX バッファが 256 バイトのため、長いプログラムを `LIST` するときは上部の `Poll` スライダーを **`50ms`** にするか、**`LIST 10,150`** / **`LIST 160,290`** のように分けて表示すると確実に綺麗に読めます。

### `Poll` スライダー（画面更新間隔）の目安
| 設定値 | おすすめの場面 |
|---|---|
| **`50ms`** | 20行以上の長いプログラムを `LIST` するとき / 画面変化を細かく見たいとき |
| **`80ms`〜`100ms`** | 普段のプログラミング・文字入力・`MJ` コマンド操作（標準） |
| **`120ms`〜`150ms`** | `Direct` モードでゲーム（`INKEY()` 等）を遊ぶとき / `ESC` やキー反応を軽くしたいとき |

> 📝 **プログラム実行（`RUN`）と終了後の操作について**：  
> - `RUN` を実行すると自動で `Direct` モードに切り替わります（手打ちで `run` + `Enter` したときも同様です）。
> - `END` や最終行到達でプログラムが**正常終了したあと**は、`Direct` のままになっています（`OK` だけではプログラム内の `?"OK"` 表示と区別できないため）。そのまま `run` や `list` を打つこともできますが、画面編集（`Edit:ON`）に戻したいときは上部の **`Direct`** ボタンを 1 回押すか **`ESC`** を押してください。
> - `Break`（`ESC`）後やゲーム終了後に `Edit:ON` で入力するときは、画面上の文字が残っている行で `Enter` を押すとその文字も一緒に送信されてしまうため、**空いている下の行へ移動するか `CLS` してから** 入力してください。

---

## 参考リンク・ライセンス・着想元について
- **FlashAir Developers（アーカイブ）**: https://flashair-developers.github.io/website/
- **FlashAir 開発者向け非公式 wiki**: https://seesaawiki.jp/flashair-dev/
- IJAirJack は Lua スクリプトも HTML/JavaScript も **100% 新規オリジナル実装** であり、**MIT License** で公開しています（`LICENSE` 参照）。
- [tomos2027/ichigojam-term-esp32](https://github.com/tomos2027/ichigojam-term-esp32) を「ブラウザからシリアル経由で IchigoJam を操作する」コンセプトの着想元として参考にさせていただきました（※本プロジェクトは FlashAir / Lua 向けに完全新規実装しています）。
- 同梱の `ijairterm/font.bin` は IchigoJam 互換の 8×8 ビットマップフォントデータ（[IchigoJam](https://ichigojam.net/) / jig.jp）を使用しています。

---

## ⚠️ 免責事項（Disclaimer）
本ソフトウェアおよびドキュメントは **現状のまま（AS-IS）** 提供され、動作の完全性・安全性・特定目的への適合性を保証するものではありません。本プロジェクトを使用したことにより生じた機器の故障・データの消失・通信トラブルその他いかなる損害についても、作者および関係者は一切の責任を負いません。すべて **利用者ご自身の責任** においてご利用ください。

- **生成 AI の利用について**：本プロジェクトのソースコード・ドキュメント・設定ツール等の作成には生成 AI を利用しています。内容をご確認のうえ、自己責任でご利用ください。
