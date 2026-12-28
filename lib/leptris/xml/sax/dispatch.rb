# frozen_string_literal: true

# Event-side half of the #801 pre-pass: restores escaped names, and
# folds ATTLIST defaults into start_element pairs. The input-side half
# (BOM, §2.11 EOL, §3.3.3 attribute whitespace, DOCTYPE subsets, name
# escaping) lives in InputNormalizer.
#
# Both engine transports (Native callback bridge and the FFI handler
# struct) dispatch through this wrapper when bytes were normalized;
# with a nil normalizer every call is a straight pass-through.
class Leptris::XML::SAX::Dispatch
  attr_accessor :normalizer

  def initialize(document)
    @document = document
    @normalizer = nil
    @start_one_arg =
      document.method(:start_element).arity == 1
  rescue NameError
    @start_one_arg = false
  end

  def start_document
    @document.start_document
  end

  def end_document
    @document.end_document
  end

  def start_element(name, attrs = nil)
    ctx = @normalizer
    if ctx && attrs && (ctx.encode_names? || !ctx.attlist_defaults.empty?)
      if ctx.encode_names?
        name = ctx.decode_name(name)
        attrs = attrs.map { |pair| [ctx.decode_name(pair[0]), pair[1]] }
      end
      defaults = ctx.attlist_defaults[name]
      if defaults && !defaults.empty?
        present = {}
        attrs.each { |pair| present[pair[0]] = true }
        defaults.each do |an, av|
          next if present[an]
          present[an] = true
          attrs << [an, av.dup.force_encoding(Encoding::UTF_8)]
        end
      end
    end
    if @start_one_arg
      @document.start_element(name)
    else
      @document.start_element(name, attrs || [])
    end
  end

  def end_element(name)
    ctx = @normalizer
    name = ctx.decode_name(name) if ctx && ctx.encode_names?
    @document.end_element(name)
  end

  def characters(text)
    @document.characters(text)
  end

  def comment(text)
    @document.comment(text)
  end

  def cdata_block(text)
    @document.cdata_block(text)
  end

  def processing_instruction(target, data)
    ctx = @normalizer
    target = ctx.decode_name(target) if ctx && ctx.encode_names?
    @document.processing_instruction(target, data)
  end

  def start_prefix_mapping(prefix, uri)
    ctx = @normalizer
    prefix = ctx.decode_name(prefix) if ctx && ctx.encode_names? && prefix
    @document.start_prefix_mapping(prefix, uri)
  end

  def end_prefix_mapping(prefix)
    ctx = @normalizer
    prefix = ctx.decode_name(prefix) if ctx && ctx.encode_names? && prefix
    @document.end_prefix_mapping(prefix)
  end

  def error(message, line = 0, column = 0)
    @document.error(message, line, column)
  end
end
