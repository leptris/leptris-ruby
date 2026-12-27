# frozen_string_literal: true

# Entry for `require "leptris/xml/native"` (the native layer's documented
# require). The layer auto-loads with `require "leptris"` (TODO.perf/02)
# through native_layer.rb, which picks the per-minor bundle
# (leptris_native_<major>_<minor>). Without this file the require resolves to the
# unversioned `native.<ext>` — a SECOND copy of the extension whose C
# symbol table is never resolved (resolve! ran on the first copy), so the
# first Native.parse_binding_document call jumps through a NULL function
# pointer. Route the require to the loader instead; require is idempotent.
require "leptris/xml/native_layer"
