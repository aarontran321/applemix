cask "orchardmixer" do
  version "0.1.2"
  # Tools/release.sh updates the version above; nothing records the zip's hash
  # here, because the release workflow builds the zip after the version commit.
  # Each release publishes OrchardMixer-<version>.zip.sha256 to check by hand.
  sha256 :no_check

  url "https://github.com/aarontran321/orchardmixer/releases/download/v#{version}/OrchardMixer-#{version}.zip"
  name "OrchardMixer"
  desc "Menu bar volume mixer with a slider for every app"
  homepage "https://github.com/aarontran321/orchardmixer"

  depends_on macos: ">= :sonoma"

  app "OrchardMixer.app"

  uninstall quit: "dev.applemix.AppleMix"

  zap trash: "~/Library/Preferences/dev.applemix.AppleMix.plist"
end
