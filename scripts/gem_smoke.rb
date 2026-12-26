# frozen_string_literal: true

# Post-publish smoke (the teptris-ruby gem-smoke template): the
# INSTALLED gem from rubygems — not the checkout — must parse,
# query, mutate, serialize, and validate, with the native layer
# when the platform ships it. Also guards the #318 class: the
# NODE_* constants must exist in the shipped layer (a packaging
# skew surfaces as a NameError on first use, not at require).
#
# The shared harnesses install this gem with `gem install --local --force`
# (leptris/.github native_install_smoke.sh) — no dependency resolution — so
# the runtime dependency (ffi) may be absent, or present-but-inert on Ruby
# >= 4.1 (ffi's platform gems cap required_ruby_version below it). Make it
# loadable before requiring leptris.
require_relative "gem_bootstrap"
LeptrisGemBootstrap.load_ffi!
require "leptris"

abort "SMOKE FAIL: leptris did not define Leptris::VERSION" unless defined?(Leptris::VERSION)
puts "leptris #{Leptris::VERSION} on #{RUBY_PLATFORM} (ruby #{RUBY_VERSION})"

doc = Leptris::XML.parse("<r id='1'><a x='2'>t1</a><a>t2</a></r>")
raise "parse: root" unless doc.root.name == "r"
raise "xpath: children" unless doc.root.xpath("a").size == 2
# //a from DOCUMENT level: document-node context (libxml2/nokogiri
# semantics, engine 1.9.358+) — doc.at_xpath("a") would correctly be
# nil (the document's child is r, not a).
raise "attr read" unless doc.at_xpath("//a")["x"] == "2"

doc.at_xpath("//a").content = "z"
raise "mutate" unless doc.at_xpath("//a").content == "z"
raise "serialize" unless doc.to_xml.include?('<a x="2">z</a>')

rng = Leptris::XML::RelaxNG.parse(
  '<element name="r" xmlns="http://relaxng.org/ns/structure/1.0">' \
  "<attribute name=\"id\"/></element>")
rng_doc = Leptris::XML::Document.parse(%q{<r id='1'/>})
raise "rng verdict" unless rng.valid?(rng_doc)
raise "rng errors shape" unless rng.validate_errors(rng_doc).is_a?(Array)
raise "rng report shape" unless rng.validate_report(rng_doc).is_a?(Array)

# The #318 class: node-kind constants must live in the shipped
# Ruby layer (plain constants cannot go missing with the lib).
raise "NODE constants" unless Leptris::XML::FFI::NODE_ELEMENT

layer = defined?(Leptris::XML::NATIVE_FAST) ? "native" : "ffi"

# A PLATFORM gem carries a bundle for every minor lib/leptris/supported.rb
# declares, so THIS ruby's bundle must activate — a silent fallback ships
# the native read layer dead (the ruby#645 class). The ruby-platform gem
# compiles at install and falls back to FFI by contract when no toolchain
# is present, so the assertion is platform-gem only.
loaded = Gem.loaded_specs["leptris"]
if loaded && !loaded.platform.to_s.eql?("ruby") && layer != "native"
  abort "SMOKE FAIL: the native read layer did not ride on ruby " \
        "#{RUBY_VERSION} (#{loaded.full_name}) — the FFI surface took the load"
end

puts "SMOKE OK (#{layer} layer)"
