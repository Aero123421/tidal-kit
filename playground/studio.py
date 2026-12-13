"""Produce / verify TidalStudio.html after zig build studio-web."""
from player import build

if __name__ == "__main__":
    build("studio")
