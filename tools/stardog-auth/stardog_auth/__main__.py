"""Command path and options are explicit; no heuristic parsing of CLI positionals."""
import argparse
import sys

from .runner import AuthError, Runner


def main():
    parser = argparse.ArgumentParser(description="Run a Stardog command with explicit non-interactive authentication.")
    parser.add_argument("--config", required=True, help="JSON configuration path; credentials use file/env references")
    parser.add_argument("--tool", required=True, choices=("stardog", "stardog-admin"))
    parser.add_argument("--server", required=True)
    parser.add_argument("--command", nargs="+", required=True, help="query, db list, db backup, server backup, etc.")
    parser.add_argument("arguments", nargs=argparse.REMAINDER, help="Separate downstream options and arguments with --")
    args = parser.parse_args()
    arguments = args.arguments
    if arguments and arguments[0] == "--":
        arguments = arguments[1:]
    try:
        return Runner.from_file(args.config).run(args.tool, args.command, arguments, server=args.server)
    except AuthError as error:
        print("stardog-auth: " + str(error), file=sys.stderr)
        return 125
    except KeyboardInterrupt:
        return 130
    except BrokenPipeError:
        return 141


if __name__ == "__main__":
    sys.exit(main())
