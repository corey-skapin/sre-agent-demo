// The one contract every scenario slot module receives from infra/ticketing/main.bicep. Add a field here only for something every slot can use.
@export()
type TicketingContext = {
  @description('Region of the ticketing workload group.')
  location: string

  @description('Short lowercase prefix shared with the rest of the demo.')
  namePrefix: string

  @description('Eight hex characters the deploy script derives; part of the web app name.')
  siteSuffix: string

  @description('Name of the ticketing web app (Friday release).')
  siteName: string

  @description('Resource ID of the ticketing web app.')
  siteId: string

  @description('Resource ID of the ticketing Log Analytics workspace.')
  workspaceId: string

  @description('Resource ID of the ticketing action group, the seam alert rules point at.')
  actionGroupId: string

  @description('Object ID of the retained SRE agent identity. A slot that needs a grant for it must say so in its pull request: tests/Test-TicketingTemplate.ps1 fails on any role it does not know.')
  agentPrincipalId: string

  @description('Tags for every resource, without the slot tag.')
  tags: object
}
