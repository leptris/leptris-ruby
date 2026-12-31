# frozen_string_literal: true

# #841: the source (ruby-platform) gem builds libleptris through
# extconf.rb with the engine defaults, where LEPTRIS_ENABLE_ICONV=ON
# makes CMake call find_package(Iconv REQUIRED). MSVC mswin has no
# iconv, so `gem install leptris` from source aborted there. The
# source build must pass the same capability set as the platform gem
# builds (the Rakefile's CMAKE_FLAGS), which disables iconv.
RSpec.describe "source gem engine build flags" do
  let(:root) { File.expand_path("..", __dir__) }
  let(:extconf) do
    File.read(File.join(root, "ext/leptris/native/extconf.rb"))
  end
  let(:rakefile) { File.read(File.join(root, "Rakefile")) }

  it "disables iconv like the platform gem build" do
    expect(extconf).to include('"-DLEPTRIS_ENABLE_ICONV=OFF"')
  end

  it "passes the Rakefile platform build flags the source build controls" do
    flags = rakefile[/CMAKE_FLAGS = %w\[(.*?)\]\.freeze/m, 1].split
    expect(flags).to include("-DLEPTRIS_ENABLE_ICONV=OFF")
    # The source build swaps UTF8PROC on (it builds the vendored
    # utf8proc); every other platform-gem flag must match.
    required = flags - ["-DLEPTRIS_ENABLE_UTF8PROC=OFF"]
    required.each do |flag|
      expect(extconf).to include(flag)
    end
    expect(extconf).to include('"-DLEPTRIS_ENABLE_UTF8PROC=ON"')
  end
end
