# frozen_string_literal: true

require "open3"

RSpec.describe "require \"leptris/xml/native\"" do
  # `require "leptris"` already auto-loads the native layer
  # (TODO.perf/02) through native_layer.rb, which picks the per-minor
  # bundle. Before this entry existed, the documented
  # `require "leptris/xml/native"` resolved to the unversioned
  # native.bundle — a second copy of the extension whose symbol table
  # is never resolved — and the first Document.parse through
  # Native.parse_binding_document segfaulted on a NULL call.
  it "routes to the auto-loaded layer and parses without crashing" do
    lib = File.expand_path("../../lib", __dir__)
    script = 'require "leptris"; require "leptris/xml/native"; ' \
             'doc = Leptris::XML::Document.parse(%q{<a><b/></a>}); ' \
             'puts "parsed:#{doc.root.name}"'
    out, status = Open3.capture2e(RbConfig.ruby, "-I", lib, "-e", script)
    expect(status).to be_success, out
    expect(out).to include("parsed:a")
  end
end
