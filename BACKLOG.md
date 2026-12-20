# Backlog

Known gaps, written down so they are not lost. Nothing here has a date: each
item is done when it is done, and every change still has to pass the test suite
and the release checks.

## Probing

The three probing gaps are closed in 1.12.0: a DoH fallback asks
`https://1.1.1.1/dns-query` when the range, resolver and retry find nothing and
probes only new valid IPv4 answers; old curl builds get a bounded queue (at most
20 addresses at 6 s on the first pass, 4 at 12 s on the retry, with the cut
named); and the post-write check requests every pinned name and every pinned
address at `/attachments/0/0/probe.png`, failing on 403/421, 5xx and no answer
and naming the failing address.

## Testing

1. **The real UAC consent dialog and an elevated double-click are still manual.**
   1.12.0 drives the real `.bat` files through `cmd` for the VPN menu choices 1
   and 2, `remove-pins.bat` with and without a pin block, a declined elevation
   prompt (with `fltmc`/`powershell` stubbed) and the script's refusal of a
   system hosts write without administrator rights; the version and
   missing-`.ps1` paths stay covered too. A headless run cannot answer the
   Windows UAC dialog or observe the second elevated process, so those stay a
   manual check: confirm that double-clicking `fix-discord-media.bat` raises the
   UAC prompt, clicking Yes opens the elevated run, and declining it prints
   `Administrator rights were declined.` and changes nothing.
2. **Config selection, diagnostics and isolation are covered by the stubbed
   suite.** `LOCALAPPDATA`/`APPDATA` are redirected inside the test root so the
   real user `last-config.txt` is only compared before and after; config
   selection and sweep (`-ShowConfigs`, `-Config`, `-MaxConfigs`, remembering
   the working config, early stop on blackhole, `-RestartZapret`, `-Prompt`,
   fallback for a missing saved name), the diagnostics scenarios (system proxy,
   answering IPv6, unavailable DoH, hosts write exception, split tunneling) and
   the real `.bat` paths above are all exercised offline. What remains manual is
   the live `winws2`/UAC part, not these branches.

## Documentation

The antivirus documentation gaps (Russian safety list, quarantined `.ps1`, the
precondition of the interceptor line, the indirect WinDivert detection, why
`SecurityCenter2` is not queried) are closed in 1.10.0, together with the guard
that the entry point still enables the VPN menu. There is no separate 1.9.2
release: the `.bat` bytes change in 1.10.0 anyway, and shipping one
documentation release plus one behaviour release back to back would only make
the changelog longer.
