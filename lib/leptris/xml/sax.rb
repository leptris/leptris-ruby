# frozen_string_literal: true

require "ffi"

module Leptris
  module XML
    module SAX
      autoload :Document, "leptris/xml/sax/document"
      autoload :Parser, "leptris/xml/sax/parser"
      autoload :Recorder, "leptris/xml/sax/recorder"
      autoload :DomDispatch, "leptris/xml/sax/dom_dispatch"
      autoload :Records, "leptris/xml/sax/records"
      autoload :InputNormalizer, "leptris/xml/sax/input_normalizer"
      autoload :Dispatch, "leptris/xml/sax/dispatch"
    end
  end
end
