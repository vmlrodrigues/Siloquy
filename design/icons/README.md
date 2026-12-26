# App icon sources

`siloquy-icon-dev.svg` uses the same five bars as the in-app wordmark and
the `SiloquyWaveform` menu bar template. Dev, private beta and production share
the artwork. Only local builds add the DEV badge in the Dock.
Regenerate the waveform icon set from the repository root with

    for s in 16 32 64 128 256 512 1024; do
      rsvg-convert -w $s -h $s design/icons/siloquy-icon-dev.svg \
        -o Siloquy/Assets.xcassets/AppIcon-Dev.appiconset/$s-mac.png
    done

The command uses `rsvg-convert` from librsvg. During `make local`, `make beta-app` and `make dmg`,
`scripts/package-dev-icon.sh` includes the complete 1× and 2× set in the
standalone icon file before signing. The older `siloquy-icon.svg` and
`AppIcon.appiconset` belong to the 0.18.x builds.
