cask "portside" do
  version "1.1.1"
  sha256 "febacaf60e9eb28d441cd15fcb98d0c7d7383dcd02d9a624fb04282925fce0d2"

  url "https://github.com/voiddev-in/Portside/releases/download/v#{version}/Portside-#{version}-universal.dmg?download=1",
      verified: "github.com/voiddev-in/Portside/"
  name "Portside"
  desc "Manage local development servers, project logs, ports and startup services"
  homepage "https://voiddev-in.github.io/Portside/"

  depends_on macos: ">= :sonoma"

  app "Portside.app"

  caveats <<~EOS
    This build is ad hoc signed and has no Apple notarization.
    Review https://support.apple.com/en-us/102445 if macOS blocks first launch.
  EOS
end
