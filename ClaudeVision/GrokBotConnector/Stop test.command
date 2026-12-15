#!/bin/bash
for name in testtimeout testtunnel testbridge; do
  /bin/launchctl remove "local.openvision.$name" 2>/dev/null || true
done
