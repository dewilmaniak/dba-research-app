"""Keep tests away from the real app data.

Some tests use ``app.main.db`` and change the Mendeley login stored there. Pointing DATA_DIR at
a throwaway folder before ``app.config`` is imported keeps the user's real database, login and
PDF cache untouched (``load_dotenv`` never overrides a variable that is already set).
"""
import os
import tempfile

os.environ["DATA_DIR"] = tempfile.mkdtemp(prefix="dba-tests-")
