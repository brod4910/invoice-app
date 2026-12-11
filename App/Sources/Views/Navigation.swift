import SwiftData
import SwiftUI

/// Every screen the main stack can open. All pushes go through one typed path, so links
/// can't fight each other (mixing view-based links with a path made screens push again and again).
enum Route: Hashable {
    case job(Job)
    case allJobs
    case settings
    case monthlyInvoices
    case monthlyInvoice(ClientProperty, Date)
    case invoicePreview(Job)
    case sentInvoices
}

/// The main stack's path, shared with the screens on it so a button can open the next screen.
@Observable
@MainActor
final class Navigator {
    var path: [Route] = []

    func open(_ route: Route) {
        // A quick double tap shouldn't stack the same screen twice.
        guard path.last != route else { return }
        path.append(route)
    }
}

extension View {
    /// The screens for `Route`, registered once at the root of the main stack.
    func routeDestinations() -> some View {
        navigationDestination(for: Route.self) { route in
            switch route {
            case .job(let job): JobDetailView(job: job)
            case .allJobs: JobsListView()
            case .settings: SettingsView()
            case .monthlyInvoices: MonthlyInvoicesView()
            case .monthlyInvoice(let property, let month): MonthlyInvoiceView(property: property, month: month)
            case .invoicePreview(let job): InvoicePreviewView(job: job)
            case .sentInvoices: SentInvoicesView()
            }
        }
    }
}
