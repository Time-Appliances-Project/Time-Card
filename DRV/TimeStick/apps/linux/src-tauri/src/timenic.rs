//! Local TimeNIC service. It is restricted to a single administrator-selected
//! desktop UID and controls only the PHC resolved from the selected NIC.
#[path = "timenic/service.rs"]
mod timenic;

fn main() -> Result<(), Box<dyn std::error::Error>> {
    timenic::serve()
}
