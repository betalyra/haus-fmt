#!/usr/bin/env node
/** Runs the server: `haus-language-server --stdio`, or over Node's IPC when an extension starts it (`--node-ipc`). */
import { createConnection, ProposedFeatures } from "vscode-languageserver/node"
import { serve } from "./server.js"

serve(createConnection(ProposedFeatures.all))
