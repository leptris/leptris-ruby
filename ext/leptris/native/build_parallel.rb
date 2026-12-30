# frozen_string_literal: true

# Resolve the parallel job count for the install-time cmake builds in
# extconf.rb without trusting arbitrary MAKEFLAGS tokens (#833).
#
# GNU make's jobserver protocol makes Bundler's parallel installer
# export MAKEFLAGS="<client flags> --jobserver-auth=<r>,<w>" (older
# makes: --jobserver-fds=<r>,<w>; newer: --jobserver-auth=fifo:<path>)
# for the duration of `bundle install --jobs N`. The previous code
# passed the first MAKEFLAGS token straight to `cmake -j`, which
# handed cmake "--jobserver-auth=7,8" and failed the engine build.
#
# Only a real numeric jobs argument is accepted: `-j<N>`, `-j <N>`,
# `--jobs=<N>` / `--jobs <N>`. A bare `-j` followed by a non-number
# (the jobserver spelling) is ignored. If MAKEFLAGS names no count,
# CMAKE_BUILD_PARALLEL_LEVEL is used when numeric, else the caller's
# default.
module LeptrisNativeBuild
  module_function

  # @param env [Hash{String=>String}] environment (MAKEFLAGS etc.)
  # @param default [Integer] value when no numeric job count is found
  # @return [String] a positive integer string safe for `cmake -j`
  def parallel_level(env = ENV, default: 4)
    tokens = env.fetch("MAKEFLAGS", "").to_s.split
    tokens.each_with_index do |tok, i|
      if (m = /\A-j(\d+)\z/.match(tok)) || (m = /\A--jobs=(\d+)\z/.match(tok))
        n = m[1].to_i
        return n.to_s if n.positive?
      elsif tok == "-j" || tok == "--jobs"
        nxt = tokens[i + 1]
        return nxt if nxt && /\A\d+\z/.match?(nxt) && nxt.to_i.positive?
      end
    end
    level = env["CMAKE_BUILD_PARALLEL_LEVEL"].to_s.strip
    return level if /\A\d+\z/.match?(level) && level.to_i.positive?

    default.to_s
  end
end
