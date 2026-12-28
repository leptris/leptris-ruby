# frozen_string_literal: true

# Streaming pre-pass for Leptris::XML::SAX::Parser (leptris-ruby#801).
#
# The pinned engine (libleptris 1.10.19.0,
# src/leptris/sax/streaming.c) feeds both SAX transports — one-shot
# leptris_sax_parse and incremental leptris_sax_parser_feed — through
# one state machine that:
#
#   * never applies XML 1.0 §2.11 line-end normalization: CRLF and
#     lone CR reach the callbacks verbatim;
#   * scans attribute values without §3.3.3 literal-whitespace folding,
#     so a literal TAB/LF survives while the DOM parser folds it to a
#     space;
#   * rejects a Name whose first byte is non-ASCII (sxs_is_name_start
#     has no high byte in sxs_chartype, although sxs_is_name_char
#     accepts 0x80-0xFF continuation bytes);
#   * scans DOCTYPE to the first '>' (sxs_step_top's naive loop), so
#     any internal subset breaks the top-level state;
#   * has no BOM handling.
#
# This normalizer sits in front of the engine bytes and repairs all
# five in the binding:
#
#   * strips a leading UTF-8 BOM;
#   * folds CRLF/CR to LF across chunk boundaries (§2.11);
#   * folds literal TAB/LF inside attribute-value quotes to SPACE
#     (§3.3.3), leaving character references and predefined entities
#     textual so the engine decodes them afterwards — a literal
#     newline folds to a space while `&#10;` stays a newline, the
#     libxml2/Nokogiri result;
#   * buffers a DOCTYPE with an internal subset, parses the subset
#     (ATTLIST defaults + internal general ENTITY declarations), and
#     emits the subset-stripped DOCTYPE to the engine;
#   * escapes element/attribute/PI names into an injective ASCII name
#     space when they start with a non-ASCII byte or contain an
#     underscore, and restores them in the callback dispatch.
#
# The transform is incremental: every chunk boundary (including a
# one-byte chunking of the whole document) produces the same events as
# the one-shot string lane. Callers without any trigger keep the
# untouched direct engine feed.
class Leptris::XML::SAX::InputNormalizer
  BOM = "\xEF\xBB\xBF".b.freeze

  TEXT_STOP = /[<&]/n
  ATTR_DQ_STOP = /["&\t\n]/n
  ATTR_SQ_STOP = /['&\t\n]/n
  DOCTYPE_START = "<!DOCTYPE".b.freeze
  CDATA_START = "<![CDATA[".b.freeze
  DOCTYPE_SUBSET_RE = /<!DOCTYPE[^>]*\[/n
  ATTR_WS_RE = /=\s*"[^"]*[\t\n]|=\s*'[^']*[\t\n]/n
  NONASCII_NAME_RE =
    /<\/?[\x80-\xFF]|[ \t\n\r]\K[\x80-\xFF][^ \t\n\r=>\/"']*[ \t\n\r]*=/n

  HEX_BYTE = Array.new(256, false)
  (0..9).each { |d| HEX_BYTE[0x30 + d] = true }
  (0..5).each do |d|
    HEX_BYTE[0x41 + d] = true
    HEX_BYTE[0x61 + d] = true
  end
  HEX_BYTE.freeze
  HEX_VAL = Array.new(256, -1)
  (0..9).each { |d| HEX_VAL[0x30 + d] = d }
  (0..5).each do |d|
    HEX_VAL[0x41 + d] = 10 + d
    HEX_VAL[0x61 + d] = 10 + d
  end
  HEX_VAL.freeze

  # Normalize a raw attribute-value source slice (used by the DOM
  # fallback's raw-attribute lane): folds literal whitespace to a
  # space and decodes character/predefined references to characters.
  def self.normalize_attr_value(raw)
    return raw if raw.nil?
    s = raw.b
    unless s.include?('&') || s.include?("\t") || s.include?("\n") ||
           s.include?("\r")
      return raw
    end
    new(encode_names: false).normalize_attr_source(s)
                       .force_encoding(raw.encoding)
  end

  # Decide whether a full string needs the pre-pass, and whether the
  # engine's Name scanner needs the ASCII escape.
  def self.transform_plan(string)
    s = string.b
    encode = NONASCII_NAME_RE.match?(s)
    transform =
      encode ||
      s.start_with?(BOM) ||
      s.include?("\r") ||
      (s.include?("<!DOCTYPE") && DOCTYPE_SUBSET_RE.match?(s)) ||
      ((s.include?("\t") || s.include?("\n")) && ATTR_WS_RE.match?(s))
    [transform, encode]
  end

  # Bidirectional, injective ASCII name escape: bytes in the safe
  # ASCII Name set pass through; `_` and every other byte (including
  # UTF-8 bytes) become `_HH`. Decoding `_HH` is exact because the
  # encoder never emits a raw `_`.
  SAFE_NAME_BYTES = Array.new(256, false)
  (0x41..0x5A).each { |b| SAFE_NAME_BYTES[b] = true }
  (0x61..0x7A).each { |b| SAFE_NAME_BYTES[b] = true }
  (0x30..0x39).each { |b| SAFE_NAME_BYTES[b] = true }
  [0x2E, 0x3A, 0x2D].each { |b| SAFE_NAME_BYTES[b] = true }
  SAFE_NAME_BYTES.freeze

  def self.encode_name(name)
    out = String.new(encoding: Encoding::BINARY)
    name.each_byte do |b|
      if SAFE_NAME_BYTES[b]
        out << b
      else
        out << '_' << format("%02X", b)
      end
    end
    out
  end

  def self.decode_name(name)
    s = name.b
    return name unless s.include?('_')
    out = String.new(encoding: Encoding::BINARY)
    i = 0
    n = s.bytesize
    while i < n
      b = s.getbyte(i)
      if b == 0x5F && i + 2 < n
        h1 = HEX_VAL[s.getbyte(i + 1)]
        h2 = HEX_VAL[s.getbyte(i + 2)]
        if h1 >= 0 && h2 >= 0
          out << ((h1 << 4) | h2)
          i += 3
          next
        end
      end
      out << b
      i += 1
    end
    out.force_encoding(Encoding::UTF_8)
  end

  attr_reader :entities, :attlist_defaults

  def initialize(encode_names: false)
    @encode_names = encode_names
    @entities = {}
    @attlist_defaults = {}
    @state = :text
    @name_buf = bin
    @quote = nil
    @tail = bin
    @dt_buf = bin
    @dt_in_subset = false
    @dt_quote = nil
    @dt_comment = false
    @dt_subset_start = nil
    @dt_subset_end = nil
    @pushback = bin
    @bom_done = false
    @bom_head = bin
    @eol_cr = false
    @expansion_budget = 8_000_000
  end

  def encode_names?
    @encode_names
  end

  def decode_name(name)
    return name unless @encode_names && name
    self.class.decode_name(name)
  end

  def feed(chunk)
    s = chunk.b
    return "" if s.empty?

    unless @bom_done
      @bom_head << s
      if @bom_head.start_with?(BOM)
        s = @bom_head.byteslice(3, @bom_head.bytesize - 3) || bin
        @bom_done = true
      elsif BOM.start_with?(@bom_head) && @bom_head.bytesize < 3
        return ""
      else
        s = @bom_head
        @bom_done = true
      end
      @bom_head = bin
    end

    s = eol_normalize(s)
    return "" if s.empty?

    if @pushback.empty?
      process(s)
    else
      data = @pushback + s
      @pushback = bin
      process(data)
    end
  end

  def finish
    out = bin
    unless @bom_done
      @bom_done = true
      head = @bom_head
      @bom_head = bin
      unless head.empty?
        s = eol_normalize(head)
        out << process(s) unless s.empty?
      end
    end
    if @eol_cr
      @eol_cr = false
      out << "\n".b
    end
    out << finish_scanner
    out
  end

  # Final attribute-value normalization for an ATTLIST default literal
  # (and a DOM raw attribute value): literal whitespace folds to a
  # space; character references, predefined entities and declared
  # internal entities expand to their characters.
  def normalize_attr_source(raw, depth = 0)
    s = raw.b
    out = bin
    i = 0
    n = s.bytesize
    while i < n
      b = s.getbyte(i)
      if b == 0x26 # &
        if (term = s.index(';', i + 1)) && term - i <= 64
          token = s.byteslice(i + 1, term - i - 1)
          decoded = decode_attr_ref(token, depth)
          if decoded
            out << decoded
            i = term + 1
            next
          end
        end
        out << b
        i += 1
      elsif b == 0x0D
        # CRLF is one end-of-line before §3.3.3 runs: one space.
        out << 0x20
        i += 1
        i += 1 if i < n && s.getbyte(i) == 0x0A
      elsif b == 0x09 || b == 0x0A
        out << 0x20
        i += 1
      else
        out << b
        i += 1
      end
    end
    out
  end

  private

  def bin
    String.new(encoding: Encoding::BINARY)
  end

  def eol_normalize(chunk)
    out = bin
    if @eol_cr
      @eol_cr = false
      if chunk.getbyte(0) == 0x0A
        chunk = chunk.byteslice(1, chunk.bytesize - 1) || bin
      end
      out << 0x0A
      return out if chunk.empty?
    end
    if chunk.getbyte(chunk.bytesize - 1) == 0x0D
      @eol_cr = true
      chunk = chunk.byteslice(0, chunk.bytesize - 1)
      return out if chunk.empty?
    end
    if chunk.include?("\r")
      chunk = chunk.gsub(/\r\n?/n, "\n")
    end
    out << chunk
  end

  def name_byte?(b)
    (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) ||
      (b >= 0x30 && b <= 0x39) || b == 0x5F || b == 0x3A ||
      b == 0x2D || b == 0x2E || b >= 0x80
  end

  def name_start_byte?(b)
    (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) ||
      b == 0x5F || b == 0x3A || b >= 0x80
  end

  def ws_byte?(b)
    b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D
  end

  def emit_name(out, buf)
    out << (@encode_names ? self.class.encode_name(buf) : buf)
  end

  def process(data)
    out = bin
    i = 0
    len = data.bytesize
    while i < len
      case @state
      when :text
        idx =
          if @entities.empty?
            data.index('<', i)
          else
            data.index(TEXT_STOP, i)
          end
        if idx.nil?
          out << data.byteslice(i, len - i)
          i = len
          break
        elsif idx > i
          out << data.byteslice(i, idx - i)
          i = idx
        end
        b = data.getbyte(i)
        if b == 0x3C # <
          if i + 1 >= len
            @pushback = data.byteslice(i, len - i)
            break
          end
          c1 = data.getbyte(i + 1)
          if c1 == 0x2F # /
            out << data.byteslice(i, 2)
            i += 2
            @name_buf = bin
            @state = :end_name
          elsif c1 == 0x3F # ?
            out << data.byteslice(i, 2)
            i += 2
            @name_buf = bin
            @state = :pi_target
          elsif c1 == 0x21 # !
            avail = len - i
            if avail < 9 && bang_prefix?(data, i, avail)
              @pushback = data.byteslice(i, avail)
              break
            end
            if avail >= 4 && data.byteslice(i, 4) == "<!--".b
              out << data.byteslice(i, 4)
              i += 4
              @tail = bin
              @state = :comment
            elsif avail >= 9 && data.byteslice(i, 9) == CDATA_START
              out << data.byteslice(i, 9)
              i += 9
              @tail = bin
              @state = :cdata
            elsif avail >= 9 && data.byteslice(i, 9) == DOCTYPE_START
              @dt_buf = bin
              @dt_buf << DOCTYPE_START
              @dt_in_subset = false
              @dt_quote = nil
              @dt_comment = false
              @dt_subset_start = nil
              @dt_subset_end = nil
              i += 9
              @state = :doctype
            else
              out << data.byteslice(i, 2)
              i += 2
              @state = :decl
            end
          else
            out << 0x3C
            i += 1
            @name_buf = bin
            @state = :start_name
          end
        else
          # '&' with declared entities present
          status, name, end_i = scan_ref(data, i, len)
          if status == :more
            @pushback = data.byteslice(i, len - i)
            break
          elsif status == :ref && !name.start_with?('#') &&
                (rep = @entities[name])
            if @expansion_budget < rep.bytesize
              out << data.byteslice(i, end_i - i)
              i = end_i
            else
              @expansion_budget -= rep.bytesize
              data = rep + data.byteslice(end_i, len - end_i)
              len = data.bytesize
              i = 0
            end
          else
            take = status == :ref ? end_i - i : 1
            out << data.byteslice(i, take)
            i += take
          end
        end

      when :start_name
        b = data.getbyte(i)
        if name_byte?(b)
          @name_buf << b
          i += 1
        else
          emit_name(out, @name_buf)
          @name_buf = bin
          @state = :tag_after_name
        end

      when :end_name
        b = data.getbyte(i)
        if name_byte?(b)
          @name_buf << b
          i += 1
        else
          emit_name(out, @name_buf)
          @name_buf = bin
          @state = :end_after_name
        end

      when :end_after_name
        b = data.getbyte(i)
        if b == 0x3E # >
          out << b
          i += 1
          @state = :text
        else
          out << b
          i += 1
        end

      when :tag_after_name
        b = data.getbyte(i)
        if ws_byte?(b)
          out << b
          i += 1
        elsif b == 0x2F # /
          out << b
          i += 1
          @state = :self_close
        elsif b == 0x3E # >
          out << b
          i += 1
          @state = :text
        elsif b == 0x3D # = (malformed: no attr name)
          out << b
          i += 1
          @state = :attr_pre_value
        elsif name_byte?(b)
          @name_buf = bin
          @state = :attr_name
        else
          out << b
          i += 1
        end

      when :attr_name
        b = data.getbyte(i)
        if name_byte?(b)
          @name_buf << b
          i += 1
        else
          emit_name(out, @name_buf)
          @name_buf = bin
          @state = :attr_after_name
        end

      when :attr_after_name
        b = data.getbyte(i)
        if ws_byte?(b)
          out << b
          i += 1
        elsif b == 0x3D # =
          out << b
          i += 1
          @state = :attr_pre_value
        elsif b == 0x3E # >
          out << b
          i += 1
          @state = :text
        elsif b == 0x2F # /
          out << b
          i += 1
          @state = :self_close
        else
          @state = :tag_after_name
        end

      when :attr_pre_value
        b = data.getbyte(i)
        if ws_byte?(b)
          out << b
          i += 1
        elsif b == 0x22 || b == 0x27 # " or '
          out << b
          i += 1
          @quote = b
          @state = :attr_value
        elsif b == 0x3E # >
          out << b
          i += 1
          @state = :text
        elsif b == 0x2F # /
          out << b
          i += 1
          @state = :self_close
        else
          out << b
          i += 1
          @state = :attr_bare_value
        end

      when :attr_bare_value
        b = data.getbyte(i)
        if b == 0x3E # >
          out << b
          i += 1
          @state = :text
        elsif ws_byte?(b)
          out << b
          i += 1
          @state = :tag_after_name
        else
          out << b
          i += 1
        end

      when :attr_value
        stop_re = @quote == 0x22 ? ATTR_DQ_STOP : ATTR_SQ_STOP
        idx = data.index(stop_re, i)
        if idx.nil?
          out << data.byteslice(i, len - i)
          i = len
          break
        elsif idx > i
          out << data.byteslice(i, idx - i)
          i = idx
        end
        b = data.getbyte(i)
        if b == @quote
          out << b
          i += 1
          @quote = nil
          @state = :tag_after_name
        elsif b == 0x26 # &
          if @entities.empty?
            out << b
            i += 1
          else
            status, name, end_i = scan_ref(data, i, len)
            if status == :more
              @pushback = data.byteslice(i, len - i)
              break
            elsif status == :ref && !name.start_with?('#') &&
                  @entities.key?(name)
              out << expand_entity_for_attr(name, 0)
              i = end_i
            else
              take = status == :ref ? end_i - i : 1
              out << data.byteslice(i, take)
              i += take
            end
          end
        elsif b == 0x09 || b == 0x0A || b == 0x0D
          out << 0x20
          i += 1
        else
          out << b
          i += 1
        end

      when :self_close
        b = data.getbyte(i)
        out << b
        i += 1
        @state = b == 0x3E ? :text : :tag_after_name

      when :comment
        combined = @tail + data.byteslice(i, len - i)
        @tail = bin
        idx = combined.index("-->".b)
        if idx
          out << combined.byteslice(0, idx + 3)
          rest = combined.byteslice(idx + 3, combined.bytesize - idx - 3) || bin
          @state = :text
          data = rest
          i = 0
          len = data.bytesize
        else
          keep = combined.bytesize >= 2 ? 2 : combined.bytesize
          emit_len = combined.bytesize - keep
          out << combined.byteslice(0, emit_len) if emit_len > 0
          @tail = combined.byteslice(emit_len, keep)
          i = len
        end

      when :cdata
        combined = @tail + data.byteslice(i, len - i)
        @tail = bin
        idx = combined.index("]]>".b)
        if idx
          out << combined.byteslice(0, idx + 3)
          rest = combined.byteslice(idx + 3, combined.bytesize - idx - 3) || bin
          @state = :text
          data = rest
          i = 0
          len = data.bytesize
        else
          keep = combined.bytesize >= 2 ? 2 : combined.bytesize
          emit_len = combined.bytesize - keep
          out << combined.byteslice(0, emit_len) if emit_len > 0
          @tail = combined.byteslice(emit_len, keep)
          i = len
        end

      when :pi_target
        b = data.getbyte(i)
        if name_byte?(b)
          @name_buf << b
          i += 1
        else
          emit_name(out, @name_buf)
          @name_buf = bin
          if b == 0x3F # ?
            if i + 1 >= len
              # Chunk ends after '?': hold it as the pi_rest tail so a
              # '>' on the next chunk closes the PI.
              @tail = data.byteslice(i, 1)
              i += 1
              @state = :pi_rest
            elsif data.getbyte(i + 1) == 0x3E # >
              out << data.byteslice(i, 2)
              i += 2
              @state = :text
            else
              out << 0x3F
              i += 1
              @tail = bin
              @state = :pi_rest
            end
          else
            out << b
            i += 1
            @tail = bin
            @state = :pi_rest
          end
        end

      when :pi_rest
        combined = @tail + data.byteslice(i, len - i)
        @tail = bin
        idx = combined.index("?>".b)
        if idx
          out << combined.byteslice(0, idx + 2)
          rest = combined.byteslice(idx + 2, combined.bytesize - idx - 2) || bin
          @state = :text
          data = rest
          i = 0
          len = data.bytesize
        else
          keep = combined.bytesize >= 1 ? 1 : combined.bytesize
          emit_len = combined.bytesize - keep
          out << combined.byteslice(0, emit_len) if emit_len > 0
          @tail = combined.byteslice(emit_len, keep)
          i = len
        end

      when :decl
        idx = data.index('>', i)
        if idx
          out << data.byteslice(i, idx + 1 - i)
          i = idx + 1
          @state = :text
        else
          out << data.byteslice(i, len - i)
          i = len
        end

      when :doctype
        stop = false
        while i < len
          b = data.getbyte(i)
          i += 1
          @dt_buf << b
          if @dt_comment
            @dt_comment = false if @dt_buf.bytesize >= 3 &&
                                   @dt_buf.byteslice(-3, 3) == "-->".b
          elsif @dt_quote
            @dt_quote = nil if b == @dt_quote
          else
            if b == 0x22 || b == 0x27
              @dt_quote = b
            elsif b == 0x5B # [
              @dt_in_subset = true
              @dt_subset_start ||= @dt_buf.bytesize - 1
            elsif b == 0x5D # ]
              if @dt_in_subset
                @dt_in_subset = false
                @dt_subset_end = @dt_buf.bytesize - 1
              end
            elsif b == 0x3E # >
              if !@dt_in_subset && (@dt_subset_end || !@dt_subset_start)
                complete_doctype(out)
                @state = :text
                stop = true
                break
              end
            end
            if @dt_in_subset && @dt_buf.bytesize >= 4 &&
               @dt_buf.byteslice(-4, 4) == "<!--".b
              @dt_comment = true
            end
          end
        end
        next if stop
      end
    end
    out
  end

  # True when `avail` bytes at i could still grow into '<!--',
  # '<![CDATA[' or '<!DOCTYPE' (chunk boundary inside '<!' dispatch).
  def bang_prefix?(data, i, avail)
    part = data.byteslice(i, avail)
    return true if avail < 4 && "<!--".b.start_with?(part)
    return true if avail < 9 && CDATA_START.start_with?(part)
    return true if avail < 9 && DOCTYPE_START.start_with?(part)
    false
  end

  # Parse '&name;' / '&...;' at data[i].
  # Returns [:more, nil, 0] (chunk ended inside a possible ref),
  # [:none, nil, 0] ('&' is not a complete reference) or
  # [:ref, name, end_i] where name excludes '&' and ';'.
  def scan_ref(data, i, len)
    j = i + 1
    return [:more, nil, 0] if j >= len
    b = data.getbyte(j)
    if b == 0x23 # '#'
      j += 1
      return [:more, nil, 0] if j >= len
      if data.getbyte(j) == 0x78 || data.getbyte(j) == 0x58 # x X
        j += 1
        start = j
        while j < len && HEX_BYTE[data.getbyte(j)]
          j += 1
        end
        return [:more, nil, 0] if j >= len
        if j > start && data.getbyte(j) == 0x3B
          return [:ref, data.byteslice(i + 1, j - i - 1), j + 1]
        end
        return [:none, nil, 0]
      else
        start = j
        while j < len && data.getbyte(j) >= 0x30 && data.getbyte(j) <= 0x39
          j += 1
        end
        return [:more, nil, 0] if j >= len
        if j > start && data.getbyte(j) == 0x3B
          return [:ref, data.byteslice(i + 1, j - i - 1), j + 1]
        end
        return [:none, nil, 0]
      end
    end
    return [:none, nil, 0] unless name_start_byte?(b)
    j += 1
    while j < len && name_byte?(data.getbyte(j))
      j += 1
    end
    return [:more, nil, 0] if j >= len
    return [:none, nil, 0] unless data.getbyte(j) == 0x3B
    [:ref, data.byteslice(i + 1, j - i - 1), j + 1]
  end

  def finish_scanner
    out = bin
    unless @pushback.empty?
      out << @pushback
      @pushback = bin
    end
    case @state
    when :start_name, :attr_name, :end_name, :pi_target
      emit_name(out, @name_buf) unless @name_buf.empty?
      @name_buf = bin
    when :doctype
      out << @dt_buf
      @dt_buf = bin
    when :comment, :cdata, :pi_rest
      out << @tail unless @tail.empty?
      @tail = bin
    end
    out
  end

  def complete_doctype(out)
    buf = @dt_buf
    @dt_buf = bin
    if @dt_subset_start && @dt_subset_end && @dt_subset_end > @dt_subset_start
      subset = buf.byteslice(@dt_subset_start + 1,
                             @dt_subset_end - @dt_subset_start - 1)
      parse_internal_subset(subset)
      header = buf.byteslice(0, @dt_subset_start)
      header = header.sub(/[ \t\n]+\z/n, "")
      tail = buf.byteslice(@dt_subset_end + 1,
                           buf.bytesize - @dt_subset_end - 1)
      out << header << tail
    else
      out << buf
    end
    @dt_in_subset = false
    @dt_quote = nil
    @dt_comment = false
    @dt_subset_start = nil
    @dt_subset_end = nil
  end

  def parse_internal_subset(subset)
    i = 0
    n = subset.bytesize
    while i < n
      if subset.getbyte(i) == 0x3C # <
        head4 = subset.byteslice(i, 4)
        if head4 == "<!--".b
          j = subset.index("-->".b, i + 4)
          i = j ? j + 3 : n
        elsif subset.byteslice(i, 2) == "<?".b
          j = subset.index("?>".b, i + 2)
          i = j ? j + 2 : n
        elsif subset.byteslice(i, 9) == "<!DOCTYPE".b
          j = subset.index('>', i + 9)
          i = j ? j + 1 : n
        elsif subset.byteslice(i, 9) == "<!ATTLIST".b
          j, body = read_declaration(subset, i + 9)
          parse_attlist(body) if body
          i = j
        elsif subset.byteslice(i, 8) == "<!ENTITY".b
          j, body = read_declaration(subset, i + 8)
          parse_entity_decl(body) if body
          i = j
        elsif subset.byteslice(i, 9) == "<!ELEMENT".b ||
              subset.byteslice(i, 10) == "<!NOTATION".b
          j, _body = read_declaration(subset, i + 2)
          i = j
        else
          i += 1
        end
      elsif subset.getbyte(i) == 0x25 # % parameter entity ref
        j = subset.index(';', i)
        i = j ? j + 1 : n
      else
        i += 1
      end
    end
  end

  def read_declaration(s, start)
    i = start
    n = s.bytesize
    quote = nil
    while i < n
      b = s.getbyte(i)
      if quote
        quote = nil if b == quote
      elsif b == 0x22 || b == 0x27
        quote = b
      elsif b == 0x3E # >
        return [i + 1, s.byteslice(start, i - start)]
      end
      i += 1
    end
    [n, s.byteslice(start, n - start)]
  end

  def skip_ws(s, i)
    n = s.bytesize
    i += 1 while i < n && ws_byte?(s.getbyte(i))
    i
  end

  def read_name_token(s, i)
    n = s.bytesize
    start = i
    i += 1 if i < n && name_start_byte?(s.getbyte(i))
    while i < n && name_byte?(s.getbyte(i))
      i += 1
    end
    [s.byteslice(start, i - start), i]
  end

  def read_quoted(s, i)
    b = s.getbyte(i)
    return [nil, i] unless b == 0x22 || b == 0x27
    j = s.index(b == 0x22 ? '"' : "'", i + 1)
    return [nil, s.bytesize] unless j
    [s.byteslice(i + 1, j - i - 1), j + 1]
  end

  def parse_entity_decl(body)
    return unless body
    i = skip_ws(body, 0)
    n = body.bytesize
    return if i >= n
    return if body.getbyte(i) == 0x25 # % parameter entity
    name, i = read_name_token(body, i)
    return if name.empty?
    i = skip_ws(body, i)
    return if i >= n
    if body.getbyte(i) == 0x22 || body.getbyte(i) == 0x27
      value, = read_quoted(body, i)
      @entities[name] ||= value if value
    end
    # External (SYSTEM/PUBLIC) entities are not fetched: references
    # stay textual, matching the engine's own unknown-entity path.
  end

  def parse_attlist(body)
    return unless body
    n = body.bytesize
    i = skip_ws(body, 0)
    elem, i = read_name_token(body, i)
    return if elem.empty?
    defaults = (@attlist_defaults[elem] ||= [])
    while i < n
      i = skip_ws(body, i)
      break if i >= n
      attr, i = read_name_token(body, i)
      break if attr.empty?
      i = skip_ws(body, i)
      break if i >= n
      if body.getbyte(i) == 0x28 # (
        depth = 0
        while i < n
          b = body.getbyte(i)
          i += 1
          if b == 0x28
            depth += 1
          elsif b == 0x29
            depth -= 1
            break if depth <= 0
          end
        end
      else
        while i < n && !ws_byte?(body.getbyte(i))
          i += 1
        end
      end
      i = skip_ws(body, i)
      break if i >= n
      default_value = nil
      if body.byteslice(i, 9) == "#REQUIRED".b
        i += 9
      elsif body.byteslice(i, 8) == "#IMPLIED".b
        i += 8
      elsif body.byteslice(i, 6) == "#FIXED".b
        i = skip_ws(body, i + 6)
        raw, i = read_quoted(body, i)
        default_value = normalize_attr_source(raw) if raw
      elsif body.getbyte(i) == 0x22 || body.getbyte(i) == 0x27
        raw, i = read_quoted(body, i)
        default_value = normalize_attr_source(raw) if raw
      else
        while i < n && !ws_byte?(body.getbyte(i))
          i += 1
        end
      end
      if default_value && defaults.none? { |an, _| an == attr }
        defaults << [attr, default_value]
      end
    end
  end

  def decode_attr_ref(token, depth)
    return nil if depth > 16
    if token.getbyte(0) == 0x23 # #
      rest = token.byteslice(1, token.bytesize - 1)
      if rest.getbyte(0) == 0x78 || rest.getbyte(0) == 0x58
        digits = rest.byteslice(1, rest.bytesize - 1)
        return nil if digits.empty?
        cp = digits.to_i(16)
      else
        return nil unless rest.bytesize > 0
        cp = rest.to_i(10)
      end
      return nil if cp <= 0 || cp > 0x10FFFF || (cp >= 0xD800 && cp <= 0xDFFF)
      begin
        return [cp].pack("U").b
      rescue RangeError
        return nil
      end
    end
    case token
    when "amp".b then return "&".b
    when "lt".b then return "<".b
    when "gt".b then return ">".b
    when "quot".b then return '"'.b
    when "apos".b then return "'".b
    end
    rep = @entities[token]
    return nil unless rep
    normalize_attr_source(rep, depth + 1)
  end

  # Replace declared internal general entity references in an
  # attribute-value replacement text. Literal whitespace and character
  # references pass through unchanged (libxml2 keeps them, verified:
  # `<!ENTITY e "a\tb">` in an attribute keeps the TAB).
  def expand_entity_for_attr(name, depth)
    rep = @entities[name]
    return "".b unless rep
    return "".b if depth > 16
    s = rep.b
    out = bin
    i = 0
    n = s.bytesize
    while i < n
      b = s.getbyte(i)
      if b == 0x26 # &
        if (term = s.index(';', i + 1)) && term - i <= 64
          token = s.byteslice(i + 1, term - i - 1)
          if token.getbyte(0) != 0x23 && @entities.key?(token)
            out << expand_entity_for_attr(token, depth + 1)
            i = term + 1
            next
          end
        end
      end
      out << b
      i += 1
    end
    out
  end
end
