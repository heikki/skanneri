# Signs an app bundle: sign_app <app>
# Sign with the certificate "Skanneri Dev" when the keychain has it, else sign ad hoc.
# macOS keeps a folder permission of an ad hoc app only until the next build.
# With the certificate, the permission stays after a rebuild.
sign_app() {
  local identity=-
  if security find-identity -p codesigning 2>/dev/null | grep -q '"Skanneri Dev"'; then
    identity="Skanneri Dev"
  fi
  codesign --force --sign "$identity" "$1"
}
