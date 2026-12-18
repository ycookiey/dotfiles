# MSVC でビルドする (C++・CMake・NMake)

- Git Bash や pwsh から MSVC でビルドするときは、同じ pwsh の呼び出しの中で開発用の環境を読み込んでから cmake を呼ぶ。呼び出しをまたぐと環境は消える
  - `& '<VS>\Common7\Tools\Launch-VsDevShell.ps1' -Arch amd64 -SkipAutomaticLocation | Out-Null` → `cmake -S <src> -B <build> -G "NMake Makefiles" -DCMAKE_BUILD_TYPE=Release` → `cmake --build <build>`
  - 読み込まずに呼ぶと `nmake` が見つからず、configure で止まる
- `vswhere.exe` は PATH に無いことがあり、Installer の場所にも無いことがある(Build Tools だけの環境)。`Launch-VsDevShell.ps1` は `Program Files (x86)\Microsoft Visual Studio\*\*\Common7\Tools\` と `Program Files\Microsoft Visual Studio\*\*\Common7\Tools\` を `Get-ChildItem -Recurse -Depth 4` で探す。版が複数あれば新しいほうを使う
- 読み込み中に `'vswhere.exe' is not recognized` と出ても、環境は読み込めていることがある。cmake の configure が通るかで確かめる
- exe の版の情報 (VERSIONINFO): `StringFileInfo` だけでは、説明・製品名などの文字列を `FileVersionInfo` で読めず空になる。`BLOCK "VarFileInfo"` に `VALUE "Translation", <言語>, <コードページ>` (例: `0x0411, 1200`) を足し、`StringFileInfo` の `BLOCK` の名前 (例: `"041104b0"`) と合わせる。数値の版 (`FILEVERSION`) は無くても読める
