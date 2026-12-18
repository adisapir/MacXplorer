cask "maxplorer" do
  version "1.10"
  sha256 "70ff115b587cc8af2f326a1a81ccce2ad241f29f372834ee4c376a6601d2417d"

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
