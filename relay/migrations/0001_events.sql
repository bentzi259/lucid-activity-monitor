-- Usage statistics (POST /v1/events). One row per event. Only fixed words and numbers; no IP, no free text.
-- The server's clock sets `day`. install_id is set only on daily/page/feature rows; perf and log rows never carry it.
CREATE TABLE events (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  day TEXT NOT NULL,            -- UTC yyyy-MM-dd
  kind TEXT NOT NULL,           -- daily | page | feature | perf | log
  install_id TEXT,
  app_version TEXT NOT NULL,
  build INTEGER NOT NULL,
  macos TEXT NOT NULL,          -- major.minor
  family TEXT, chip TEXT, helper TEXT, motion TEXT, picture TEXT, appearance TEXT,
  battery INTEGER, cpu_p INTEGER, cpu_e INTEGER, gpu_cores INTEGER,
  page TEXT, feature TEXT,
  metric TEXT, bucket INTEGER,
  subsystem TEXT, category TEXT, code TEXT, level TEXT, n INTEGER
);
-- Every index costs a row written per event on the free plan, so there are only two.
CREATE INDEX events_day_kind ON events (day, kind);
CREATE INDEX events_kind_install ON events (kind, install_id, day);
