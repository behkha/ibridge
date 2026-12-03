#!/usr/bin/env bash
# Compiles the iPhone's spam scorer with the sample texts and runs it. Exit 1 when an invariant breaks.
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build
swiftc -O -o build/spam-check ../../ios/iBridge/Model/Spam.swift main.swift
./build/spam-check
