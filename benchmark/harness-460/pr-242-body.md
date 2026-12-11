## Summary

Task #242 / TODO.SOTA B1: the last red perf row, the moxml+leptris BUILD row. Two commits, both on the per-element cost budget of the builder path:

1. **The primed mint calls the C singleton directly.** `create_primed_element` went through the binding's `Document#native_create_element`, a Ruby frame that re-`to_s`ed the name and re-branched on `context.nil?` before calling `NativeNode.create_element` — which takes exactly the four arguments the adapter already held. The frame is gone; the adapter now issues the C call itself.

2. **The attribute write takes the native face.** `set_attribute` bridged every write back across the seam: `to_binding` minted an FFI::Pointer, wrapped it as a binding `Leptris::XML::Node` (a second wrapper object per write, cached in `@binding_of`), then ran `Element#[]=` which re-derived the same engine call the C `nn_set_attribute` face performs in one dispatch. A `SET_ATTRIBUTE_NATIVE` capability probe (same idiom as `SET_TEXT_NATIVE` from #426) routes NativeNode receivers to `set_attribute` and leaves every other adapter shape on the untouched bridge. Cache coherence is unchanged — the resolver still invalidates after the adapter returns.

Deletion experiments ran first per the campaign protocol: the native-cache insert per mint measured neutral (pristine 1.760x vs no-insert 1.779x, 5 interleaved pairs) and stays; the `doc_klass_for_kind` lookup is two ivar reads against an already-~0 hash side, sub-threshold, untouched.

## Measurement

31-rep interleaved CPU-time A/B, 250 records, same-window pairs (`wt/460-harness/build_bench.rb`):

- Lever 1 (mint frame): base median 1.957x → 1.883x, base loses 5/5 pairs
- Lever 2 (attribute face): 1.847x → 1.549x vs lever-1 state, 5/5 pairs
- Full stack vs pristine `sota/04-performance`: **base median 1.888x → 1.535x, 5/5 pairs** (~19%; campaign baseline 2.722x at start)

Walk row unchanged and green (0.834x); sanity bytes identical (37700).

## Test plan

- [x] adapter/attribute/attribute_resolver/element/document/xpath/builder/node + the leptris adapter battery: 305 examples, 0 failures
- [x] rubocop clean on the touched file
- [x] allocation-guard suite: same single pre-existing ox-adapter failure as the pristine tip (verified on base), leptris rows all pass
