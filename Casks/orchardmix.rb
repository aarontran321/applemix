cask "orchardmix" do
  version "0.1.5"
  # Tools/release.sh updates the version above; nothing records the zip's hash
  # here, because the release workflow builds the zip after the version commit.
  # Each release publishes OrchardMix-<version>.zip.sha256 to check by hand.
  sha256 :no_check

  url "https://github.com/aarontran321/orchardmix/releases/download/v#{version}/OrchardMix-#{version}.zip"
  name "OrchardMix"
  desc "Menu bar volume mixer with a slider for every app"
  homepage "https://github.com/aarontran321/orchardmix"

  depends_on macos: ">= :sonoma"

  app "OrchardMix.app"

  uninstall quit: "dev.applemix.AppleMix"

  zap trash: "~/Library/Preferences/dev.applemix.AppleMix.plist"
end
