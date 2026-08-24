# TK AutoClicker

TK AutoClicker は、Apple Silicon 搭載 Mac で指定座標の色を監視し、色の変化を検出したときにキーボードまたはマウスイベントを送出するメニューバーアプリです。

> [!IMPORTANT]
> 現在は設計段階で、アプリ本体はまだ実装されていません。

## 初版で予定している機能

- 1〜60秒間隔で、単一のディスプレイ座標を監視
- 現在のマウスポインタ位置から、監視座標と色を同時に取得
- SDR/sRGB 8-bit RGBへ正規化した色の比較
- RGB各成分に共通の許容差を指定（初期値5）
- 不一致から一致へ変化したときだけイベントを1回送出
- 次の不一致を検出した後に再び発火可能
- 次のいずれかのイベントを設定
  - 1つの仮想キーコードと、Command・Option・Control・Shiftの組み合わせ
  - 左クリック
  - 左ダブルクリック
  - 右クリック
- グローバルショートカットによる開始・停止と座標・色の取得
- 設定の保存と、権限・実行状態・直近の判定結果の表示

初期ショートカットは次の予定です。

| 操作 | ショートカット |
| --- | --- |
| 開始・停止の切り替え | `Control + Option + Command + R` |
| 座標と色の取得 | `Control + Option + Command + C` |

ショートカットは設定画面から変更可能にします。

## イベント送出の動作

- キーイベントは、送出時点で入力フォーカスを持つアプリへ送られます。
- マウスイベントは、発火時点のマウスポインタ位置へグローバルに送られます。
- ポインタが最前面アプリの外にある場合でも送出するため、別のアプリをアクティブ化または操作する可能性があります。
- 起動直後の最初の色取得は基準状態の確立だけに使い、イベントを送出しません。
- アプリは毎回停止状態で起動し、スリープ、画面構成の変更、権限の取消、画面取得エラーなどを検出した場合は自動再開せず停止します。

`CGEvent` は送出先がイベントを処理したか確認できません。Secure Input、保護されたコンテンツ、対象アプリの実装などにより、イベントが無視される場合があります。

## 動作環境

- Apple Silicon 搭載 Mac
- macOS 15.2以降
- 個人利用を想定

Mac App Storeでの配布は予定していません。初版ではDeveloper ID署名、公証、DMG作成、自動更新、ログイン時起動も対象外です。

## 必要な権限

本アプリの動作には、macOSの「プライバシーとセキュリティ」で次の許可が必要です。

- 画面収録: 指定座標の色を取得するため
- アクセシビリティ: キーボードまたはマウスイベントを送出するため

グローバルショートカットには `RegisterEventHotKey` を使用し、「入力監視」権限は要求しない設計です。

## 開発環境

- macOS 15.2以降を対象にできる完全版Xcode
- Swift 6
- Apple Development署名を利用できるPersonal Team

予定している主なフレームワークは次のとおりです。

- SwiftUI / AppKit
- ScreenCaptureKit
- Core Graphics
- Carbon HIToolbox

App Sandboxは無効、Hardened Runtimeは有効とします。Apple Development署名を実機検証の必須条件とし、ad-hoc署名はコンパイル確認だけに使用します。

## 初版の対象外

- 複数ルールの同時監視
- キーシーケンス
- 中クリック、ドラッグ、押下状態の維持、スクロール
- 履歴ログの保存
- 対象アプリの固定や許可リスト
- バックグラウンドでの自動起動・自動再開
- Mac App Storeおよび第三者向け配布

## 参考資料

- [ScreenCaptureKit](https://developer.apple.com/documentation/screencapturekit)
- [CGEvent](https://developer.apple.com/documentation/coregraphics/cgevent)
- [App Sandbox](https://developer.apple.com/documentation/security/app-sandbox)
