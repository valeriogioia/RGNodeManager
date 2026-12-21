"""Select the offline release-key tool before loading the networking stack."""

import multiprocessing
import sys


def main():
    """Run one private key operation or start the normal Reticulum bridge."""
    multiprocessing.freeze_support()
    if sys.argv[1:] == ["--release-key"]:
        import release_key
        return release_key.main()

    import engine
    return engine.main()


if __name__ == "__main__":
    sys.exit(main())
