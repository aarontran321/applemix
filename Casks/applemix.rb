cask "applemix" do
  version "0.1.2"
  # Tools/release.sh updates the version above; nothing records the zip's hash
  # here, because the release workflow builds the zip after the version commit.
  # Each release publishes AppleMix-<version>.zip.sha256 to check by hand.
  sha256 :no_check

  url "https://github.com/aarontran321/applemix/releases/download/v#{version}/AppleMix-#{version}.zip"
  name "AppleMix"
  desc "Menu bar volume mixer with a slider for every app"
  homepage "https://github.com/aarontran321/applemix"

  depends_on macos: ">= :sonoma"

  app "AppleMix.app"

  uninstall quit: "dev.applemix.AppleMix"

  zap trash: "~/Library/Preferences/dev.applemix.AppleMix.plist"
end
