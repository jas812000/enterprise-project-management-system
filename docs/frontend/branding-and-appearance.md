# EPMS Branding and Appearance Standard

The approved A1 Structured E represents enterprise governance, Teams, Projects and Tasks. Preserve its proportions and separated squares. The original approved light and dark PNG artwork is retained as the reference. The full light, dark and monochrome SVG wordmarks are traced from the approved lettering and preserve the geometric A1 mark. The geometric SVG symbol is the favicon; compact header branding uses the same mark. Application branding is separate from the published organization logo.

The palette uses Midnight Navy (#17365D), Royal Blue (#2563EB), Sky Blue (#60A5FA), Cloud Gray (#F1F5F9), White (#FFFFFF), Midnight Charcoal (#0F172A), Dark Slate (#1E293B) and Off White (#F8FAFC). Shared CSS variables control application surfaces, actions and focus. System theme follows device preferences. Account preferences default to System, Comfortable and Expanded. Settings are saved through the protected API and restored on login; no credentials or preference values are stored in browser storage.

Authentication uses a standalone branded layout. User-facing role names are readable display names, not internal identifiers. Authorized System and Organization Administrators manage the application name and submit, replace or remove organization logos. Name and description editing use the field-specific profile permissions. Browser preparation normalizes PNG, JPEG and WebP to a bounded PNG, trimming near-invisible transparent outer margins while retaining opaque backgrounds. Only published clean content is displayed. Refresh Branding Status checks the current scan result; no automatic mutation retry occurs. The existing scanner worker must be enabled. See [backend contracts](../appearance-and-branding.md).

The shared palette reserves separate status colors for success, warning, danger and information; status text is not conveyed by color alone. Authentication uses a restrained CSS geometric pattern.

Target WCAG AA: verify contrast, keyboard focus, accessible control names, responsive layout and non-color status messages. Automated and manual checks are required; this document is not a certification of compliance.

The workspace displays the organization name and its published logo when available. The sidebar uses labeled navigation icons in both modes. Calendar editing remains restricted to the Organization Administrator. Disposable browser acceptance uses Acme Enterprises and distinct role-specific accounts.

The minimal published identity is shared with all eligible account types, including
restricted assistants and stakeholders, without granting Organization management
or internal data access. Report templates use the published logo and names.
See [branding contracts](../appearance-and-branding.md) for limits and permissions.
