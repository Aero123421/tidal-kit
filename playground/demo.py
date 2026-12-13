"""Produce / verify TidalDemo.html after zig build demo-web."""
from player import build

if __name__ == "__main__":
    build("demo")
