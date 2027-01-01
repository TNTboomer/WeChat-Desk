# ArchiveCore Socket (`wechat-archive-core`)

Standalone module boundary for cross-version / cross-PC WeChat backup ingestion,
three-tier deterministic deduplication, `import_manifests` receipt generation, and
offline HTML word-cloud / heatmap reports.

Core implementation currently resides in `../../scripts/backup_merger.py` and
`../../scripts/report_engine.py`, wrapped by this socket package for clean future
extraction into a separate repository.
