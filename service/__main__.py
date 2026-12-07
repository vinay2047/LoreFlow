"""Run the developer help service on the loopback interface."""

import logging
import os

import uvicorn

from service.api import create_app


if __name__ == "__main__":
    logging.basicConfig(level=logging.INFO)
    logging.getLogger("httpx").setLevel(logging.WARNING)
    host = os.environ.get("LOREFLOW_BIND_HOST", "127.0.0.1")
    port = int(os.environ.get("LOREFLOW_BACKEND_PORT", "8000"))
    uvicorn.run(create_app(), host=host, port=port, access_log=False)
