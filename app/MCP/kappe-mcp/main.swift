// SPDX-License-Identifier: GPL-3.0-or-later

// kappe-mcp: the Kappe connector for Claude (MCP over stdio), embedded at Kappe.app/Contents/MacOS/kappe-mcp.
// Built by the Xcode project (project.yml) and, for its tests, by Packages/KappeMCP, whose kappe-mcp target
// is a link to this folder. All logic lives in KappeMCP.

import KappeMCP

await KappeMCPServer.main()
