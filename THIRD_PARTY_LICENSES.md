# Third-party code and assets

Rave It Out Studio's own code is released under the Unlicense (see `LICENSE`).
These bundled parts keep their own licences:

| Component | Version | Licence | Where |
|---|---|---|---|
| libogg (Xiph.Org) | 1.3.5 | BSD-3-Clause | `ThirdParty/ogg` (`COPYING`) |
| libvorbis / libvorbisenc / libvorbisfile (Xiph.Org) | 1.3.7 | BSD-3-Clause | `ThirdParty/vorbis` (`COPYING`) |
| LAME MP3 encoder | 3.100 | LGPL-2.0-or-later | `ThirdParty/lame` (`COPYING`) |

LAME is linked statically. Its full, unmodified source is in this repository (apart from the
hand-written `config.h`), so anyone can rebuild the app against a modified LAME, as the LGPL requires.

The **Rave It Out** name, logo and the Season 2 banner (`Resources/Assets.xcassets/Season2Banner.imageset`)
are Rave It Out branding. They are not covered by the Unlicense.

Rave It Out Studio is an independent app. It contains no Audacity code and is not affiliated with
or endorsed by the Audacity project or Muse Group. "Audacity" is their trademark.

The word "STUDIO" in the logo image is set in **Bebas Neue** (Dharma Type, SIL Open Font License 1.1),
rendered into the image; the font file itself is not distributed.
