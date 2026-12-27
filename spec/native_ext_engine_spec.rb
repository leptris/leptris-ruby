# frozen_string_literal: true

# `rake compile` ends in `native:ext`, which builds the per-minor MRI C
# extension. Only an engine that really compiles MRI extensions may
# build it: JRuby carries an mkmf STUB whose Makefile dies on ruby.h
# (ext/leptris/native/extconf.rb routes it to a no-op Makefile), so the
# task must skip the layer there instead of failing the compile
# (leptris-ruby#781's jruby source-install leg).
require "rake"
load File.expand_path("../rakelib/native.rake", __dir__)

RSpec.describe "LeptrisRelease.native_ext_engine?" do
  it "is true for the engines that build MRI C extensions" do
    expect(LeptrisRelease.native_ext_engine?("ruby")).to be(true)
    expect(LeptrisRelease.native_ext_engine?("truffleruby")).to be(true)
  end

  it "is false for a no-mkmf engine" do
    expect(LeptrisRelease.native_ext_engine?("jruby")).to be(false)
  end
end
