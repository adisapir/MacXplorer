cask "maxplorer" do
  version "1.10"
  sha256 "81a4e4a03dc65287b339d2e2c8467e699268255000b832435cccf5668263775b"

  url "https://doccolabs.com/downloads/maxplorer-#{version}.dmg"
  name "MaXplorer"
  desc "File manager for local and network storage"
  homepage "https://doccolabs.com/"

  livecheck do
    url "https://doccolabs.com/downloads/maxplorer-update.json"
    strategy :json do |json|
      json["version"]
    end
  end

  auto_updates true
  depends_on macos: :tahoe

  app "MaXplorer.app"

  zap trash: "~/Library/Preferences/doccolabs.MaXplorer.plist"
end
