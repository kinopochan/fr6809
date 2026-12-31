#!/bin/sh
cd "$(dirname "$0")" && gcc -O2 -Wall -o emu emu.c
