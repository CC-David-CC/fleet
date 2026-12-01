"""Fleet team operations use the authenticated WebOS Files project grants."""
from webos_storage.policy import Denied
from webos_storage.team_projects import TEAM_FIELDS, dispatch_project


def dispatch(store, principal, request):
    operation = request.get('operation')
    if not isinstance(operation, str) or operation not in TEAM_FIELDS:
        raise Denied('Unknown Fleet team command')
    return dispatch_project(store, principal, request, app='fleet')
