#!/bin/zsh
# Runs every test, optimised: the power-cut tests simulate thousands of flash reads.
cd "${0:A:h}/.." && exec swift test -c release -Xswiftc -enable-testing --scratch-path .build/tests "$@"
