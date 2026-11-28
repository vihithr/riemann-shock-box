con-leche.exe   checker for lean4export NDJSON streams
con-ron.exe     checker with the same command line and exit codes

Usage
  con-leche.exe --verified [--jobs=N] <file.ndjson>
  con-ron.exe   --verified [--jobs=N] <file.ndjson>

Options
  --verified   check in the mode covered by the soundness theorem (default)
  --trusted    skip the certificate checks
  --jobs=N     number of worker threads
  --progress   print progress

Exit code 0 means accepted, non-zero means rejected.
