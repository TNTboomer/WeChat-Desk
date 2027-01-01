# Contributing

Thank you for contributing to WeChat Desk!

## Rules
1. **Synthetic data only**: never attach or commit real chat records, nicknames, `wxid`s, keys, `.db*`, `.sqlite*`, `.jsonl`, or `.zip` binaries.
2. **Privacy guard**: enable the repo hook once after cloning:
   ```bash
   ln -sf ../../scripts/pre-commit-privacy-guard.sh .git/hooks/pre-commit
   ```
3. **Golden Corpus**: every change to XML parsing must pass all cases in `Tests/GoldenCorpus/cases.json`.
4. **Run verification before opening a PR**:
   ```bash
   ./scripts/test.sh
   ./scripts/build.sh
   ```

See [ARCHITECTURE.md](ARCHITECTURE.md) and [docs/ADR-v2.0.md](docs/ADR-v2.0.md) for module boundaries.
