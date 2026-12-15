# Kometa configuration

These configuration, collection and overlay files mirror the reviewed Hubble configuration. Credential values are replaced with `<<...>>` placeholders. Supply private values through your local Kometa setup before using these files; no credentials belong in this repository.

Collections follow the live `collections/` layout. The TV collection file is retained for reference and remains unloaded in the live configuration. Generated MetaFusion movie/TV metadata is not copied here.

Formula 1 metadata YAML is intentionally excluded from GitHub. The Sports configuration still refers to its locally maintained metadata file on Hubble. Removing the repository copies does not remove or change that live file. Fonts and poster assets remain available.


## Live overlay assets and archived configurations

The active YAML mirrors Hubble as reviewed on 15 December 2026. Connection
credentials use placeholders and trailing whitespace is normalized. Library
settings and collection definitions come from the live configuration.

- [Media information overlay](overlays/media_info.yml) defines codec, resolution and edition badges.
- [IMDb overlay](overlays/imdb_rating.yml) defines direct IMDb score bands and the unavailable-rating dash.
- [Overlay images](overlays/images/) contains all 173 images exported from Hubble, including alternate artwork.
- [Overlay fonts](overlays/fonts/) contains the two fonts referenced by the live overlays.
- [Previous GitHub overlays](backups/2026-12-15/before-live-sync/overlays/) preserves the published files before this synchronization, from commit c18ce45.
- [Overlays before the codec/rating enhancement](backups/2026-12-15/before-codec-update/overlays/) preserves the preceding configuration from commit 38fe7b8.

Archives are reference and rollback copies. They are deliberately excluded from
active synchronization and must not be added to Kometa's overlay_files list.
Earlier overlay artwork is preserved through Git history after this initial
live asset snapshot. Source overlay attribution is retained in the archives.
