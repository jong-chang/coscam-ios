# Contributing to COSCAM

> **日本語:** Issue や Pull Request は日本語でも英語でも構いません。同期の閾値やガードを緩める変更、
> 失敗した発光コマンドの再送、busy の強制解除は受け付けません。撮影や BLE に触れる変更では、
> 実機で確かめたかどうかを PR に必ず書いてください。

Thanks for your interest in COSCAM. This is a prototype that drives real flash hardware, so a few rules
exist to keep captures safe and predictable. Please read them before opening a pull request.

## Ground rules

- **Do not loosen synchronization thresholds, timeouts or guards** on your own, and never change a guard
  just to make a test pass. If you think one needs to change, open an issue first and explain why.
- **Never re-send a failed fire command (Time / Take).**
- **Never force-release (force-clear) a busy flash.**
- The multi-flash hardware gate (`iPhone19,7`, iOS 27.0.1 or later) exists because the fire-timing
  constants were measured on that combination. Supporting other devices needs new measurements, not a
  relaxed gate.

## Before you send a pull request

1. Run the host tests and the unsigned build on a Mac:

   ```bash
   HostTests/run_all.sh
   Scripts/build_unsigned.sh
   ```

   `run_all.sh` must finish with exit status 0. The `policy` suite has one known, documented failure
   (`HostTests/policy/expected-failures.txt`); any other failure is a real failure. If you change the
   number of checks in a suite, update the expected count in `HostTests/run_all.sh`.
2. **Say in the pull request whether you tested on a real device.** Capture, BLE and retry behaviour
   cannot be verified by the host tests. For any change that touches capture or BLE, state what was and
   was not checked on hardware (device model, iOS version, number of A2 units).
3. Keep the change focused, and describe what it does and why.

## Do not commit

- Signing teams (`DEVELOPMENT_TEAM`), provisioning profiles or a changed bundle identifier
- OAuth client IDs, tokens or any other secret values
- The contents of `Vendor/` or `.build/`

## Areas with limited maintenance

Photo editing (`Photo*.swift`) and Google Drive sharing (`DriveSharing.swift`) are not being actively
developed. Please open an issue before proposing large changes or removals there.

## License

By contributing, you agree that your contributions are licensed under the
[Apache License 2.0](LICENSE), the same license as the project.
