# Third-party notices and project scope

The source is published for inspection and personal setup. No repository-wide software license has been selected. If you need additional rights to redistribute or use the project, contact the repository owner. Individual dependencies retain their own terms.

- [Three.js](https://github.com/mrdoob/three.js/blob/dev/LICENSE) is installed by npm from [the lockfile](Projector/package-lock.json). The build includes Three’s license with the bundled projector. [esbuild](https://github.com/evanw/esbuild/blob/main/LICENSE.md) compiles those modules.
- The bundled typefaces and their licenses are listed in the [font notes](Fonts/README.md). The app icon is original generated artwork. The Apple system fonts remain installed on each device.
- See the [audio analysis notes](Tools/analysis-setup.md) for optional installations, attribution, licenses and model restrictions. The project downloads no weights during the basic Mac build. The multilingual alignment weights have noncommercial terms. [The romanization notes](Tools/Roman-lyrics.md) describe optional resources. Some dependencies have distinct terms for code, data and trained weights.
- The public repository excludes audio recordings, videos, lyric files, private cue catalogs, playlists, model weights and personal signing profiles. Song names used in source describe behavior or test targets. They confer no rights in recordings, lyrics, public performances or videos. Use files with appropriate permissions.

Use [the publication check](Tools/check_source.py) and inspect the complete staged diff before sharing a change. It scans the Git index or committed history for unexpected paths, media, changed binary assets, signing settings, high-risk tokens and private paths. It is an aid to manual review.
