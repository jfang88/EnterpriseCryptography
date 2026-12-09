"""Job records and result files in Azure Blob storage, and time-limited download links."""
from __future__ import annotations

import datetime as _dt
import json
import os
from typing import Optional
from urllib.parse import quote

from azure.core.exceptions import ResourceExistsError, ResourceNotFoundError
from azure.storage.blob import BlobSasPermissions, BlobServiceClient, ContentSettings, generate_blob_sas

XLSX = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"


def _utcnow() -> _dt.datetime:
    return _dt.datetime.now(_dt.timezone.utc)


def iso(t: Optional[_dt.datetime]) -> str:
    return t.strftime("%Y-%m-%dT%H:%M:%SZ") if t else ""


class JobStore:
    """<container>/<jobId>/status.json and <container>/<jobId>/<file>.xlsx.

    Uses the function app's managed identity when RESULTS_ACCOUNT_URL or AzureWebJobsStorage__accountName
    is set (download links are then user delegation SAS), otherwise the AzureWebJobsStorage connection
    string (account key SAS).
    """

    def __init__(self, service: Optional[BlobServiceClient] = None, container: Optional[str] = None):
        self.container_name = container or os.environ.get("RESULTS_CONTAINER", "p256-results")
        self.service = service or self._service()
        self.container = self.service.get_container_client(self.container_name)
        try:
            self.container.create_container()
        except ResourceExistsError:
            pass

    @staticmethod
    def _service() -> BlobServiceClient:
        url = os.environ.get("RESULTS_ACCOUNT_URL", "")
        acct = os.environ.get("AzureWebJobsStorage__accountName", "")
        if not url and acct:
            url = f"https://{acct}.blob.core.windows.net"
        if url:
            from azure.identity import DefaultAzureCredential
            cid = os.environ.get("AzureWebJobsStorage__clientId") or None
            return BlobServiceClient(url, credential=DefaultAzureCredential(managed_identity_client_id=cid))
        conn = os.environ.get("AzureWebJobsStorage", "")
        if not conn:
            raise RuntimeError("Set AzureWebJobsStorage (connection string) or RESULTS_ACCOUNT_URL")
        return BlobServiceClient.from_connection_string(conn)

    # ---- status records ---------------------------------------------------------
    def put_status(self, job_id: str, status: dict) -> None:
        self.container.upload_blob(f"{job_id}/status.json", json.dumps(status, indent=1), overwrite=True,
                                   content_settings=ContentSettings(content_type="application/json"))

    def get_status(self, job_id: str) -> Optional[dict]:
        try:
            data = self.container.download_blob(f"{job_id}/status.json").readall()
        except ResourceNotFoundError:
            return None
        return json.loads(data)

    # ---- result files -----------------------------------------------------------
    def put_file(self, job_id: str, name: str, data: bytes) -> None:
        self.container.upload_blob(
            f"{job_id}/{name}", data, overwrite=True,
            content_settings=ContentSettings(content_type=XLSX,
                                             content_disposition=f'attachment; filename="{name}"'))

    def download_url(self, job_id: str, name: str, hours: float) -> tuple[str, str]:
        """A read-only link to one result file, valid for `hours`."""
        blob = f"{job_id}/{name}"
        start = _utcnow() - _dt.timedelta(minutes=5)
        expiry = _utcnow() + _dt.timedelta(hours=hours)
        cred = self.service.credential
        account_key = getattr(cred, "account_key", None)
        kw = dict(account_name=self.service.account_name, container_name=self.container_name, blob_name=blob,
                  permission=BlobSasPermissions(read=True), start=start, expiry=expiry, protocol="https"
                  if self.service.url.startswith("https") else None)
        if account_key:
            sas = generate_blob_sas(account_key=account_key, **kw)
        else:
            udk = self.service.get_user_delegation_key(start, expiry)
            sas = generate_blob_sas(user_delegation_key=udk, **kw)
        base = self.container.url.rstrip("/")
        return f"{base}/{quote(blob)}?{sas}", iso(expiry)
