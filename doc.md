ログ的にはシンプルで、**`/usr/share/openxr/1/openxr_wivrn.json` がホスト側に存在しない**ので OpenXR が起動できていません（WiVRn は Flatpak 版で動いてるっぽいので、OpenXR ランタイムも Flatpak の中にいます）。

なので「再起動したら毎回これを打つ」で確実にいくなら、**WiVRn（Flatpak）を起動 → その“同じFlatpak環境の中で” WlxOverlay-S を起動**が一番安定です。

---

## 初回だけ：AppImage を展開しておく（FUSE回避）

```bash
cd /home/az/apps/wlx-overlay-s
./WlxOverlay-S-v25.4.2-x86_64.AppImage --appimage-extract
chmod +x /home/az/apps/wlx-overlay-s/squashfs-root/AppRun
```

WiVRn Flatpak からそのフォルダを見えるようにする：

```bash
flatpak override --user io.github.wivrn.wivrn --filesystem=/home/az/apps/wlx-overlay-s:ro
```

---

## 毎回：再起動して最初からの起動コマンド（コピペ用）

### 1) まず全部止める

```bash
pkill -f WlxOverlay-S 2>/dev/null || true
flatpak kill io.github.wivrn.wivrn 2>/dev/null || true
```

### 2) WiVRn を起動（ターミナルAで実行して起動しっぱなし）

```bash
flatpak run io.github.wivrn.wivrn
```

### 3) OpenXR ランタイム（Flatpak内）を自動検出して WlxOverlay-S 起動（ターミナルB）

```bash
WIVRN_JSON="$(flatpak run --command=sh io.github.wivrn.wivrn -lc \
  'ls -1 /app/share/openxr/1/*.json 2>/dev/null | grep -i wivrn | head -n1')"

echo "XR runtime (inside flatpak): $WIVRN_JSON"

flatpak run --command=sh io.github.wivrn.wivrn -lc \
  "XR_RUNTIME_JSON=$WIVRN_JSON \
   /home/az/apps/wlx-overlay-s/squashfs-root/AppRun --openxr --show --replace"
```

`WIVRN_JSON` が空なら、Flatpak内に “wivrn の runtime json” が見つかってないので一覧を出して確認できます：

```bash
flatpak run --command=sh io.github.wivrn.wivrn -lc 'ls -al /app/share/openxr/1'
```

---

## ちょい罠：行頭に `^[[200~` が混ざるやつ

あなたのログみたいに、貼り付け時に **行頭へ `^[[200~` が混入**すると Bash が変に解釈して失敗します。そうなったら、その行を **Ctrl+U で消してから**もう一回貼り直すのが早いです。

---

この手順だと「ホストに OpenXR ランタイムが無い問題」を踏み越えて、**WiVRn Flatpak 内の OpenXR を確実に掴んで**WlxOverlay-S を起動できます。
