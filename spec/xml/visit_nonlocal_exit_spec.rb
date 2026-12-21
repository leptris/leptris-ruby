# frozen_string_literal: true

# leptris-ruby#732: a non-local block exit (throw/break/return) out of
# the visit/traverse block must propagate untouched. The native walk
# binds the block through rb_protect and used to rb_exc_raise whatever
# rb_errinfo() returned — for a throw that is the internal ThrowData
# object, not an exception, and rb_exc_raise on it faults the VM.
RSpec.describe "Node#visit non-local block exits (leptris-ruby#732)" do
  let(:doc) do
    Leptris::XML::Document.parse(
      %(<root><sections><clause id="c1"><x><terms/></x></clause><clause id="c2"/></sections></root>)
    )
  end

  def visit_and_return(root)
    root.visit { |_node, _entering, _depth| return :ret }
    :none
  end

  it "propagates a throw out of visit" do
    result = catch(:matched) do
      doc.root.visit { |_node, _entering, _depth| throw :matched, true }
      :none
    end
    expect(result).to be(true)
  end

  it "propagates a throw out of visit_entering" do
    result = catch(:matched) do
      doc.root.visit_entering do |_node, _entering, _depth|
        throw :matched, :ok
      end
      :none
    end
    expect(result).to eq(:ok)
  end

  it "propagates a throw out of traverse" do
    result = catch(:matched) do
      doc.root.traverse { |_node| throw :matched, 42 }
      :none
    end
    expect(result).to eq(42)
  end

  it "propagates break out of visit" do
    result = doc.root.visit { |_node, _entering, _depth| break :brk }
    expect(result).to eq(:brk)
  end

  it "propagates break out of traverse" do
    result = doc.root.traverse { |_node| break :brk }
    expect(result).to eq(:brk)
  end

  it "propagates return out of visit" do
    expect(visit_and_return(doc.root)).to eq(:ret)
  end

  it "still propagates exceptions from the block" do
    expect do
      doc.root.visit { |_node, _entering, _depth| raise ArgumentError, "boom" }
    end.to raise_error(ArgumentError, "boom")
    expect { doc.root.traverse { |_node| raise "bang" } }
      .to raise_error(RuntimeError, "bang")
  end

  it "still completes the whole walk when the block returns normally" do
    seen = []
    doc.root.visit { |node, entering, _depth| seen << [node.name, entering] }
    expect(seen.first).to eq(["root", true])
    expect(seen.last).to eq(["root", false])
    count = 0
    doc.root.traverse { |_node| count += 1 }
    expect(count).to be > 0
  end
end
