"""Run the developer help service on the loopback interface."""

import logging

import uvicorn

from service.api import create_app


if __name__ == "__main__":
    logging.basicConfig(level=logging.INFO)
    logging.getLogger("httpx").setLevel(logging.WARNING)
    uvicorn.run(create_app(), host="127.0.0.1", port=8000, access_log=False)
