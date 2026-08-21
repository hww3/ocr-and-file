//! Small JSON config loader shared by filer.pike, analyze.pike, and
//! corpus/extraction tooling.
//!
//! Config file format (see config.example.json):
//! @code
//! {
//!   "watch_dir":  "/path/to/incoming",
//!   "output_dir": "/path/to/FilingCabinet",
//!   "api": {
//!     "base_url": "http://hs-mac-studio.local:8124",
//!     "token":    "..."
//!   },
//!   "models": {
//!     "ocr":      "chandra",
//!     "analysis": "gemma4"
//!   },
//!   "ocr":      { "dpi": 200, "max_tokens": 4096 },
//!   "analysis": { "max_tokens": 512 },
//!   "smtp": {
//!     "server":      "smtp.example.com",
//!     "report_addr": "you@example.com"
//!   },
//!   "batch_idle_secs": 10,
//!   "magick": "magick"
//! }
//! @endcode
//!
//! Any field may be omitted; DEFAULTS supplies a fallback. Required fields
//! (with no sane default) are validated by @[load] and cause a clear error
//! if missing.

//! Defaults merged under whatever the config file provides.
constant DEFAULTS = ([
  "magick":          "magick",
  "models": ([
    "ocr":      "chandra",
    "analysis": "gemma4",
  ]),
  "ocr": ([
    "dpi":        200,
    "max_tokens": 4096,
  ]),
  "analysis": ([
    "max_tokens": 512,
  ]),
  "batch_idle_secs": 10,
]);

//! Fields that must be present (after merging with DEFAULTS) for filer.pike
//! to run. Dotted paths into the merged mapping.
constant REQUIRED = ({
  "watch_dir",
  "output_dir",
  "api.base_url",
  "smtp.server",
  "smtp.report_addr",
});

//! Look up a dotted path ("a.b.c") in a nested mapping. Returns 0 if any
//! segment is missing.
mixed dotted_get(mapping m, string path) {
  array(string) parts = path / ".";
  mixed cur = m;
  foreach (parts, string part) {
    if (!mappingp(cur) || !has_index(cur, part)) return 0;
    cur = cur[part];
  }
  return cur;
}

//! Recursively merge @[overlay] onto @[base] (overlay wins). Mappings are
//! merged key-by-key; any other type in overlay replaces the base value
//! outright.
mapping deep_merge(mapping base, mapping overlay) {
  mapping result = base + ([]);  // shallow copy
  foreach (overlay; string key; mixed val) {
    if (mappingp(val) && mappingp(result[key])) {
      result[key] = deep_merge(result[key], val);
    } else {
      result[key] = val;
    }
  }
  return result;
}

//! Load and validate a config file. Returns the merged mapping.
//! Throws a plain string error (catch and werror it, then exit) if the
//! file cannot be read, is not valid JSON, or is missing a required field.
mapping load(string path) {
  if (!file_stat(path))
    throw(sprintf("config file not found: %s\n"
                  "Copy config.example.json to %s and fill in your values.\n",
                  path, path));

  string raw = Stdio.read_file(path);
  if (!raw)
    throw(sprintf("could not read config file: %s\n", path));

  mixed parsed;
  mixed err = catch { parsed = Standards.JSON.decode(raw); };
  if (err || !mappingp(parsed))
    throw(sprintf("config file is not a valid JSON object: %s\n", path));

  mapping merged = deep_merge(DEFAULTS, parsed);

  array(string) missing = ({});
  foreach (REQUIRED, string field) {
    mixed val = dotted_get(merged, field);
    if (!val || (stringp(val) && !sizeof(val)))
      missing += ({ field });
  }

  if (sizeof(missing))
    throw(sprintf("config file %s is missing required field(s): %s\n",
                  path, missing * ", "));

  return merged;
}

//! Resolve the config path to use: explicit @[argv_path] if given and
//! non-empty, else $OCR_FILER_CONFIG, else "./config.json".
string resolve_path(string|void argv_path) {
  if (argv_path && sizeof(argv_path)) return argv_path;
  string env = getenv("OCR_FILER_CONFIG");
  if (env && sizeof(env)) return env;
  return "config.json";
}
