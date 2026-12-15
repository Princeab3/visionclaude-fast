#!/bin/bash
cd "$(dirname "$0")" || exit 1
/usr/bin/python3 bridge.py --copy-header
