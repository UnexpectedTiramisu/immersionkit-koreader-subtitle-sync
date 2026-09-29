
- Starts a logical plugin session with a welcome document and attached controls
- Session can hand off to new document and re-attach controls whenever a subtitle document is loaded
- For the duration of a session, subtitle documents stay cached

- Displays errors popups only for the active session


- excludes these subtilte files from reader statistics by setting their document type to "pic", which the statistics plugin already excludes from statistics calculations

- hooks into dictquicklookup:init and onCloseWidget. This plugin __could__ interfere with other plugins or patches around dictionary functionality.