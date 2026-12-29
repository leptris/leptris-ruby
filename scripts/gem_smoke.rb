# frozen_string_literal: true

# Post-publish smoke (the teptris-ruby gem-smoke template): the
# INSTALLED gem from rubygems — not the checkout — must parse,
# query, mutate, serialize, and validate, with the native layer
# when the platform ships it. Also guards the #318 class: the
# NODE_* constants must exist in the shipped layer (a packaging
# skew surfaces as a NameError on first use, not at require), and
# #793: a shipped per-minor bundle must be the one that ACTIVATED.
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

# The activation gate: a gem that SHIPS a per-minor bundle must also
# ACTIVATE it on this Ruby. Presence alone proved nothing — the
# RTLD_GLOBAL Init collision (leptris-ruby#793) shipped bundles that
# required cleanly and then ran another gem's init, so
# `require "leptris/xml/native_<minor>"` returned true while
# Leptris::XML::NativeNode stayed undefined and the whole native face
# silently fell back to FFI (serialbench 2026-12-27: ubuntu/windows
# 0.08-0.26x on the ruby lanes vs macOS parity). Every platform-gem
# lane therefore asserts the shipped bundle is the LOADED one.
spec = Gem.loaded_specs["leptris"]
bundle_dir = spec && File.join(spec.gem_dir, "lib", "leptris", "xml")
shipped = bundle_dir ? Dir.glob(File.join(bundle_dir, "leptris_native_*.{bundle,so,dll}")) : []
this_minor = RUBY_VERSION[/\A\d+\.\d+/].tr(".", "_")
if shipped.any?
  mine = File.join(bundle_dir, "leptris_native_#{this_minor}.#{RbConfig::CONFIG['DLEXT']}")
  raise "SMOKE FAIL platform gem ships per-minor bundles but none for this " \
        "Ruby (wanted #{mine})" unless File.file?(mine)

  unless defined?(Leptris::XML::NATIVE_FAST)
    # DIAGNOSE before judging: re-run the loader's own require and
    # surface the real LoadError (a missing dependency, a stale
    # signature) instead of a bare "not loaded".
    begin
      require "leptris/xml/native_layer"
      diag = "the re-require activated it"
    rescue LoadError, RuntimeError => e
      diag = "#{e.class}: #{e.message}"
    end
    raise "SMOKE FAIL native bundle shipped but not activated (#{diag})"
  end

  # The PACKAGED bundle is the one that loaded — not a second copy
  # from another path (the repo checkout, a stale install).
  # File.identical? compares inodes, so a gem path reached through a
  # symlinked GEM_HOME still matches.
  loaded = $LOADED_FEATURES.any? do |path|
    File.file?(path) && File.identical?(path, mine)
  end
  raise "SMOKE FAIL native layer active but #{mine} was not the loaded copy " \
        "(#{$LOADED_FEATURES.grep(/leptris_native|\/native\./).join(', ')})" unless loaded
  puts "activation gate: #{File.basename(mine)} shipped and loaded"
else
  # A pre-#793 gem ships the un-namespaced native_<minor> bundles: say
  # so instead of claiming the gem carries no native layer at all.
  legacy = bundle_dir ? Dir.glob(File.join(bundle_dir, "native_[0-9]*.{bundle,so,dll}")) : []
  if legacy.any?
    puts "activation gate: LEGACY un-namespaced bundles shipped " \
         "(#{legacy.map { |f| File.basename(f) }.join(', ')}) — the #793 " \
         "gem-namespaced rename is not in this gem"
  else
    puts "activation gate: no per-minor bundles shipped (ruby-platform gem " \
         "on a no-mkmf engine) — the FFI surface applies"
  end
end

# The co-load lane (leptris-ruby#793, serialbench 2026-12-27): yeptris and
# teptris ship their own per-minor bundles, and all three gems used to
# export Init_native_<minor>. MRI dlopens extensions RTLD_LAZY|RTLD_GLOBAL
# (ruby 3.4 dln.c:388), so on glibc the first-loaded gem's symbol answered
# dlsym for every later gem: `require "yeptris"` then `require "leptris"`
# made leptris's require succeed while running yeptris's init — the
# native layer never loaded. leptris's bundle is gem-namespaced now
# (leptris_native_<minor> -> Init_leptris_native_<minor>); prove the
# sibling-first order activates leptris's own layer, in a FRESH process
# (this one already loaded leptris). The child runs BUNDLER-FREE — Bundler
# narrows the gem set to the Gemfile (yeptris/teptris are not
# dependencies) — over the union of the inherited gem path and the
# interpreter's own dirs, so the installed sibling gem resolves exactly
# as a user's would.
def sibling_gem_installed?(name)
  begin
    Gem::Specification.find_by_name(name)
    return true
  rescue Gem::MissingSpecError, LoadError
    nil
  end
  dirs = Gem.path + [Gem.default_dir, Gem.user_dir].compact
  dirs.any? { |dir| Dir.glob(File.join(dir, "gems", "#{name}-[0-9]*")).any? }
end

# The env hash is a DELTA over the inherited environment (a deleted key
# stays inherited), so the bundler keys ride as explicit nils. GEM_PATH
# is the union of the inherited bundle path (where ffi lives under
# `bundle exec`) and the interpreter's own dirs (where a plain
# `gem install` put the sibling).
def co_load_child_env
  env = {}
  ENV.each_key do |k|
    env[k] = nil if k == "RUBYOPT" || k.start_with?("BUNDLER_", "BUNDLE_")
  end
  rubyopt = ENV["RUBYOPT"].to_s.split.reject { |opt| opt.include?("bundler") }
  env["RUBYOPT"] = rubyopt.join(" ") unless rubyopt.empty?
  inherited = ENV["GEM_PATH"].to_s.split(File::PATH_SEPARATOR)
  inherited << ENV["GEM_HOME"] if ENV["GEM_HOME"] && !ENV["GEM_HOME"].empty?
  own = [Gem.default_dir, Gem.user_dir].compact
  env["GEM_PATH"] = (inherited + own).uniq.join(File::PATH_SEPARATOR)
  env
end

sibling = %w[yeptris teptris].find { |name| sibling_gem_installed?(name) }
if sibling
  co_load = "require \"#{sibling}\"; require \"leptris\"; " \
            "exit(defined?(::Leptris::XML::NATIVE_FAST) && " \
            "defined?(::Leptris::XML::NativeNode) ? 0 : 1)"
  out = IO.popen(co_load_child_env, [RbConfig.ruby, "-e", co_load],
                 err: [:child, :out], &:read)
  native = $?.success?
  puts "co-load lane: #{sibling}-first native=#{native ? 'defined' : 'nil'}"
  unless native
    raise "SMOKE FAIL co-load lane: require \"#{sibling}\" then \"leptris\" left " \
          "Leptris::XML::NativeNode undefined (#{out.to_s.strip[0, 400]})"
  end
else
  puts "co-load lane: skipped (no yeptris/teptris gem installed)"
end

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
