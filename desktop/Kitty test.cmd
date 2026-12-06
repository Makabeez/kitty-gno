@echo off
wsl -d Ubuntu -- bash -ic "cd /mnt/c/Github/kitty-gno && ./scripts/kitty.sh test"
pause
