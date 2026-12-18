# Security and privacy

Use only synthetic fixtures in public reports. For a suspected vulnerability, contact the maintainer privately through the GitHub profile contact link. Include the revision, platform and minimal reproduction. Omit tokens, database files and user records.

The HTTPS adapter uses an ephemeral session, refuses redirects, disables cookie and credential storage, and bounds receipt bytes. Configure a trusted endpoint. The SDK does not authenticate the caller or enforce consent. Event times and IDs can still reveal behavior. Avoid logging them in the host.

Keep the SQLite directory app-private. Apply OS file protection and backup exclusions as appropriate. Purge is a logical deletion. It cannot revoke a previously transmitted batch. Review retention, encryption and deletion requirements before collecting real data.
