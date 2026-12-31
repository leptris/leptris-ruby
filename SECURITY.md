# Security Policy

leptris-ruby is a Ruby binding for the libleptris engine: it parses
untrusted documents through a native FFI extension (`ext/leptris/native`)
built on the C engine. Memory safety and predictable resource behavior on
hostile input are part of the product, not an afterthought.

## Supported versions

The gem follows the lockstep runtime rule — the gem version is
`{engine-semver}.{binding-patch}` — and pins the engine in the `Rakefile`
(`LIBLEPTRIS_VERSION`). Security fixes land on the latest release of the
current `1.x` line and ship in the next patch release; a fix is delivered
only when the gem release carrying the fixed engine is published.

| Version | Supported |
|---|---|
| latest `1.x` gem release (e.g. the newest `1.10.z.w`) | yes |
| any earlier release/tag | no (upgrade to the latest patch) |

The support window and the patch cadence are documented in
[SUPPORT.md](SUPPORT.md): each release line receives security updates for
at least 5 years from its release date while it is the current line. The
supported-version policy is shared with the
[engine](https://github.com/leptris/leptris/blob/main/SECURITY.md) and the
lockstep bindings (`leptris-py`, `leptris-ts`, `leptris-rs`), which pin
the engine by version.

## Reporting a vulnerability

**Do not open a public issue for a security report.**

Use GitHub's private vulnerability reporting on this repository:
**Security → Advisories → Report a vulnerability** (direct link:
<https://github.com/leptris/leptris-ruby/security/advisories/new>).

Please include, when available:

- the gem version (`Leptris::VERSION`) and the engine version it pins
  (`LIBLEPTRIS_VERSION`),
- the Ruby version / platform (MRI, JRuby, TruffleRuby; OS; arch),
- the input document/expression that triggers the problem,
- the build configuration (sanitizer output, compiler, native extension
  build mode),
- the observed impact (crash, out-of-bounds access, infinite loop,
  excessive memory, code execution, information disclosure).

Most defects live in the shared C engine: if the report affects the
engine's parsing/query semantics it belongs there first (see the
[engine security policy](https://github.com/leptris/leptris/blob/main/SECURITY.md)).
Include both versions either way — the engine fix rides to this gem
through the lockstep patch release.

## What to expect

These targets align with the EU Cyber Resilience Act reporting timelines
(Reg. (EU) 2024/2847, Art. 14: 24-hour early warning, 72-hour
notification, 1-month final report) for the cases where they apply:

| Situation | Target |
|---|---|
| Report of an **actively exploited** vulnerability, or a severe memory-safety issue | **acknowledge within 24 hours** |
| Same — initial triage, severity assessment and mitigation advice | **within 72 hours** |
| Same — fixed patch release and published advisory | **within 1 month** of confirmation |
| Any other report | acknowledgment within 5 business days |

- **Triage and reproduction** in the private advisory thread. We may
  ask for the exact input, Ruby version and a minimized reproducer.
- **Fix and coordinated disclosure.** The fix lands on a private or
  public branch as circumstances require, is released through the normal
  release workflow (RubyGems Trusted Publishing + GitHub release), and
  the advisory is published with credit (unless you prefer to remain
  anonymous). Engine fixes ride through the lockstep patch release.
- **CVE assignment** is requested through the GitHub advisory when the
  issue warrants one.

Please give us a reasonable window to ship a patch before public
disclosure. We will keep you informed of the timeline in the advisory
thread.

See also: [SUPPORT.md](SUPPORT.md) (support window and patch cadence),
the engine's [memory-safety statement](https://github.com/leptris/leptris/blob/main/docs/MEMORY-SAFETY.md)
and [reproducible-builds / SBOM procedure](https://github.com/leptris/leptris/blob/main/docs/REPRODUCIBLE-BUILDS.md).

## In scope

- The Ruby library (`lib/leptris`) and the native extension
  (`ext/leptris/native/native.c`) — the hot-walk contract, FFI wrappers,
  memory ownership of returned strings and node handles.
- The gem packaging, prebuilt platform gems, and the engine build/
  vendoring scripts (`rakelib/`).
- Behavior on untrusted input reachable through the public Ruby API
  (unbounded recursion, allocation amplification, algorithmic
  complexity) when it is not caused by an explicitly disabled limit.
- The engine's C surface is covered by this policy too, because the gem
  ships it; see the [engine security policy](https://github.com/leptris/leptris/blob/main/SECURITY.md).

## Out of scope

- Vulnerabilities in third-party Ruby dependencies, unless the binding's
  handling of their output is unsafe.
- Builds with sanitizers or assertions disabled by the reporter.
- Reports that require a modified gem or a modified engine binary.
- Denial of service by simply feeding a very large document when the
  configured limits are explicitly disabled by the caller.

## Hardening in the repository

- **Lockstep engine pin**: the gem is built against a tagged libleptris
  release (`Rakefile` `LIBLEPTRIS_VERSION`); engine security releases
  are picked up through the normal lockstep ride PRs.
- **Native contract tests**: the FFI/hot-walk contract and memory
  ownership rules are pinned by the RSpec suite on every platform cell.
- **Sanitizers and fuzzing in the engine**: AddressSanitizer/leak checks,
  TSan, and nightly libFuzzer runs live in the
  [engine CI](https://github.com/leptris/leptris) on the shared C code.
- **Conformance suites** (W3C XPath, libxslt, WHATWG html5lib, XSD, DTD)
  run on every engine change, so hardening fixes cannot regress silently.

## Recognition

We are happy to credit reporters in the published advisory and in the
release notes. Thank you for helping keep document parsing safe.
