# Template for Formula/script-status.rb in the MPBunce/homebrew-tap repository.
# The release workflow fills in the version and checksum.
class ScriptStatus < Formula
  desc "Menu bar app to schedule scripts, browse results and get notified"
  homepage "https://github.com/MPBunce/script-status"
  url "https://github.com/MPBunce/script-status/archive/refs/tags/v@VERSION@.tar.gz"
  sha256 "@SHA256@"
  head "https://github.com/MPBunce/script-status.git", branch: "main"

  depends_on macos: :sonoma

  def install
    ENV["VERSION"] = version.to_s
    system "./build.sh"
    prefix.install "build/Script Status.app"

    # Formulae cannot write to /Applications, so the user runs this.
    (bin/"script-status-install").write <<~SH
      #!/bin/sh
      set -eu
      destination="${APPDIR:-/Applications}/Script Status.app"
      rm -rf "$destination"
      cp -R "#{opt_prefix}/Script Status.app" "$destination"
      echo "Installed $destination"
    SH
  end

  def caveats
    <<~EOS
      To put the app in Applications, where schedules work, run this now and after each upgrade:
        script-status-install
      Quit Script Status first if it is open. Before uninstalling, pause every script.
    EOS
  end

  test do
    assert_predicate prefix/"Script Status.app/Contents/MacOS/ScriptStatus", :executable?
  end
end
