// SPDX-License-Identifier: AGPL-3.0-or-later
// TinyMCE, self-hosted and bundled (GPL-2.0-or-later, used under GPL with license_key 'gpl'): no Tiny Cloud, no
// network calls. Only DsEditor imports this, lazily, so the editor's ~1 MB loads on the one page that uses it.
import tinymce from 'tinymce/tinymce';
import 'tinymce/models/dom';
import 'tinymce/themes/silver';
import 'tinymce/icons/default';
import 'tinymce/plugins/lists';
import 'tinymce/skins/ui/oxide/skin.js';
import 'tinymce/skins/ui/oxide/content.js';
import 'tinymce/skins/ui/oxide-dark/skin.js';
import 'tinymce/skins/ui/oxide-dark/content.js';
import 'tinymce/skins/content/default/content.js';
import 'tinymce/skins/content/dark/content.js';

export default tinymce;
