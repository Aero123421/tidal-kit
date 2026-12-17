"""Resolve the two scripted forms of tidal new or ask in a terminal."""
from pathlib import Path
import sys

import doctor

LANGUAGE_NAMES = {"zig": "Zig", "rust": "Rust", "go": "Go", "c": "C",
                  "python": "Python", "js": "JavaScript", "ts": "TypeScript"}
TEMPLATE_HINTS = {
    "counter": "Increment a counter",
    "projects": "Search a list of projects",
    "jobs": "Pick a job from a large list",
    "compose": "Edit a multiline draft",
    "queue": "Manage a print queue",
    "snippets": "Insert snippets into a draft",
    "dashboard": "Browse a file",
    "pixels": "Draw with pixels",
    "agent": "Review screenshots",
    "session": "Browse a transcript",
    "embed": "Annotate images",
    "palette": "Pick a color",
}
NATIVE = ("c", "go", "python", "rust")


def add_parser(commands):
    new = commands.add_parser(
        "new", help="create a project with local dependencies",
        usage="tidal new NAME [--language LANG] [--template TEMPLATE] [--prefix PATH | --portable]\n"
              "       tidal new LANG NAME [--template TEMPLATE] [--prefix PATH | --portable]",
        description="Run tidal new my-app in a terminal to choose a language and template. "
                    "For scripts, use tidal new my-app --language js or tidal new js my-app.",
        epilog="Run tidal list to see the templates and defaults for each language.")
    new.add_argument("positional_language", nargs="?", choices=doctor.LANGUAGES, metavar="LANG",
                     help="language before NAME (optional)")
    new.add_argument("directory", type=Path, metavar="NAME", help="new directory under an existing parent")
    new.add_argument("--language", choices=doctor.LANGUAGES, metavar="LANG",
                     help="skip prompts and use one of " + ", ".join(doctor.LANGUAGES))
    new.add_argument("--template", help="use this template instead of the default or menu")
    new.add_argument("--prefix", type=Path, metavar="PATH",
                     help="use native libraries from this build for C, Go, Python or Rust")
    new.add_argument("--portable", action="store_true", help="include Rust or Go libraries for all four SDK targets")
    new.set_defaults(action="new")
    return new


def choose(label, options, hints, default=None):
    print(f"\nChoose a {label}:", file=sys.stderr)
    answers = {}
    for number, option in enumerate(options, 1):
        suffix = " (default)" if option == default else ""
        print(f"  {number}. {option} - {hints[option]}{suffix}", file=sys.stderr)
        answers[str(number)] = answers[option] = option
        if label == "language":
            answers[hints[option].lower()] = option
    prompt = f"{label.capitalize()} (name or number"
    if default:
        prompt += f", Enter for {default}"
    while True:
        print(prompt + ", q to cancel): ", end="", file=sys.stderr, flush=True)
        line = sys.stdin.readline()
        answer = line.strip().lower()
        if not line or answer in ("q", "quit", "cancel"):
            raise ValueError("Project setup cancelled.")
        if not answer and default:
            return default
        if answer in answers:
            return answers[answer]
        print(f"Choose a listed {label} or a number from 1 to {len(options)}.", file=sys.stderr)


def validate_destination(path):
    path = path.absolute()
    if path.exists() or path.is_symlink():
        raise ValueError(f"Destination already exists: {path}")
    if not path.parent.is_dir():
        raise ValueError(f"Missing parent directory: {path.parent}")


def resolve(args):
    if args.template == "":
        raise ValueError("Expected a template name. See tidal list.")
    if args.positional_language and args.language:
        raise ValueError("Specify the language once, before NAME or with --language.")
    args.language = args.language or args.positional_language
    if args.portable and (args.prefix or args.language and args.language not in ("rust", "go")):
        raise ValueError("Use --portable with Rust or Go and omit --prefix.")
    if args.language:
        return args

    languages = ("rust", "go") if args.portable else NATIVE if args.prefix else doctor.LANGUAGES
    if args.template is not None:
        languages = [lang for lang in languages if args.template in doctor.TEMPLATES[lang]]
        if not languages:
            raise ValueError("No matching language for these options. See tidal list and tidal new --help.")
    if not (sys.stdin.isatty() and sys.stderr.isatty()):
        raise ValueError("Project setup needs a terminal. Specify --language " + languages[0] +
                         " to skip prompts. See tidal list for all choices.")
    validate_destination(args.directory)
    args.language = choose("language", languages, LANGUAGE_NAMES)
    if args.template is None:
        args.template = choose("template", doctor.TEMPLATES[args.language], TEMPLATE_HINTS,
                               doctor.DEFAULTS[args.language])
    return args
